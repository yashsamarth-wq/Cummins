/**
 * @description      : Controller class for handling the AI-driven extraction of invoice details 
 *                     from uploaded PDF documents. It uses Einstein Generative AI (Prompt Templates) 
 *                     to extract Invoice, Purchase Order, and Project Costing data from a file. 
 *                     It then compares the extracted JSON against the GOEM_SSA_Payment_Request__c 
 *                     record to validate field matches and accuracy. It also handles file linking, 
 *                     saving the JSON payload, and deleting rejected documents.
 * @author           : Yash Samarth
 * @last modified on : 10-01-2026
 **/
public with sharing class DocumentExtractionController {

    // --- Added for Test Class Mocking ---
    @TestVisible private static String mockAiResponse;

    // --- JSON Wrapper Classes ---
    public class ExtractedData {
        public Map<String, InvoiceData> invoices;
        public Map<String, POData> purchase_orders;
        public Map<String, CostingData> project_costing;
        public String Accuracy;
        public String Accracy;
    }

    public class InvoiceData {
        public String invoice_number;
        public String customer_name;
        public String esn_number;
        public String quantity;
        public String total_amount;
        public String rating;
    }

    public class POData {
        public String quantity;
        public String basic_price;
        public String rating;
    }

    public class CostingData {
        public String quantity; // Quantity field for Costing Sheet
        public String target_price;
        public String rating;
    }

    public class FieldResult {
        @AuraEnabled public String fieldName { get; set; }
        @AuraEnabled public String sfValue { get; set; }
        @AuraEnabled public String docValue { get; set; }
        @AuraEnabled public Boolean isMatched { get; set; }

        public FieldResult(String fieldName, String sfValue, String docValue, Boolean isMatched) {
            this.fieldName = fieldName;
            this.sfValue = sfValue;
            this.docValue = docValue;
            this.isMatched = isMatched;
        }
    }

    public class ValidationResult {
        @AuraEnabled public List<FieldResult> poFields { get; set; }
        @AuraEnabled public List<FieldResult> costFields { get; set; }
        @AuraEnabled public List<FieldResult> invFields { get; set; }

        @AuraEnabled public Boolean poHasMismatch { get; set; }
        @AuraEnabled public Boolean costHasMismatch { get; set; }
        @AuraEnabled public Boolean invHasMismatch { get; set; }

        @AuraEnabled public Boolean hasError { get; set; }
        @AuraEnabled public String errorMessage { get; set; }
        @AuraEnabled public Id documentId { get; set; }
        @AuraEnabled public Boolean hasMultipleInvoices { get; set; }
        @AuraEnabled public String rawJson { get; set; }
        @AuraEnabled public Integer accuracyPercentage { get; set; }

        public ValidationResult() {
            this.poFields = new List<FieldResult>();
            this.costFields = new List<FieldResult>();
            this.invFields = new List<FieldResult>();

            this.poHasMismatch = false;
            this.costHasMismatch = false;
            this.invHasMismatch = false;

            this.hasError = false;
            this.hasMultipleInvoices = false;
            this.accuracyPercentage = 0;
        }
    }

    @AuraEnabled
    public static ValidationResult processUploadedInvoice(Id recordId, Id contentDocumentId) {
        ValidationResult result = new ValidationResult();
        result.documentId = contentDocumentId;

        try {
            System.debug('=================== STARTING EXTRACTION ===================');

            // 1. Fetching related fields including Secondary_Shipment_Invoice_Amount__c
            List<GOEM_SSA_Payment_Request__c> requests = [
                SELECT Secondary_Shipment_Invoice_Number__c, Customer_Name__c, ESN__c,
                       Quantity_ESN__c, Secondary_Shipment_Invoice_Amount__c, KVA_Rating__c, SSA_Request__c,
                       SSA_Request__r.Approved_Quantity1__c,
                       SSA_Request__r.Requested_Quantity_Line__c
                FROM GOEM_SSA_Payment_Request__c WHERE Id = :recordId LIMIT 1
            ];

            if (requests.isEmpty()) {
                result.hasError = true;
                result.errorMessage = 'Salesforce record not found.';
                return result;
            }
            GOEM_SSA_Payment_Request__c sfRecord = requests[0];

            ConnectApi.EinsteinPromptTemplateGenerationsInput promptInput = new ConnectApi.EinsteinPromptTemplateGenerationsInput();
            Map<String, ConnectApi.WrappedValue> valueMap = new Map<String, ConnectApi.WrappedValue>();

            // Input 1: The uploaded PDF Document
            Map<String, Object> fileInputMap = new Map<String, Object>{'id' => contentDocumentId};
            ConnectApi.WrappedValue invVal = new ConnectApi.WrappedValue();
            invVal.value = fileInputMap;
            valueMap.put('Input:Invoice', invVal);

            // Input 2: Payment Request Record (Provides access to its notes and attachments)
            Map<String, Object> prInputMap = new Map<String, Object>{'id' => recordId};
            ConnectApi.WrappedValue prVal = new ConnectApi.WrappedValue();
            prVal.value = prInputMap;
            valueMap.put('Input:Payment_Request', prVal);

            // Input 3: SSA Request Record (Provides access to its notes and attachments)
            Map<String, Object> ssaInputMap = new Map<String, Object>{'id' => sfRecord.SSA_Request__c};
            ConnectApi.WrappedValue ssaVal = new ConnectApi.WrappedValue();
            ssaVal.value = ssaInputMap;
            valueMap.put('Input:SSA_Request', ssaVal);

            promptInput.inputParams = valueMap;
            promptInput.additionalConfig = new ConnectApi.EinsteinLlmAdditionalConfigInput();
            promptInput.additionalConfig.applicationName = 'PromptBuilderPreview';
            promptInput.isPreview = false;

            // --- CHANGED ONLY THIS BLOCK FOR TEST BYPASS ---
            String aiResponse;
            if (Test.isRunningTest() && mockAiResponse != null) {
                aiResponse = mockAiResponse;
            } else {
                ConnectApi.EinsteinPromptTemplateGenerationsRepresentation generations =
                    ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate('PDF_Document_Detail_Extraction', promptInput);
                aiResponse = generations.generations[0].text;
            }
            // -----------------------------------------------

            String cleanJson = extractJsonBlock(aiResponse);
            if (String.isBlank(cleanJson)) {
                result.hasError = true;
                result.errorMessage = 'AI response did not contain a recognizable JSON object.';
                return result;
            }

            result.rawJson = cleanJson;
            ExtractedData data = (ExtractedData) JSON.deserialize(cleanJson, ExtractedData.class);

            String rawAccuracy = String.isNotBlank(data.Accuracy) ? data.Accuracy : data.Accracy;
            Boolean hasAccuracyInJson = String.isNotBlank(rawAccuracy);
            if (hasAccuracyInJson) {
                try { result.accuracyPercentage = Integer.valueOf(rawAccuracy.replaceAll('[^0-9]', '')); }
                catch (Exception e) { result.accuracyPercentage = 0; }
            }

            // 2. UPDATED SALESFORCE RECORD VALUES
            String sfInvNum = sfRecord.Secondary_Shipment_Invoice_Number__c;
            String sfCust = sfRecord.Customer_Name__c != null ? sfRecord.Customer_Name__c.trim() : '';
            String sfESN = sfRecord.ESN__c != null ? sfRecord.ESN__c.trim() : '';
            String sfRating = sfRecord.KVA_Rating__c != null ? sfRecord.KVA_Rating__c.trim() : '';
            
            // Payment Request Invoice Amount (used for Price/Amount matching)
            Decimal sfPaymentReqAmount = sfRecord.Secondary_Shipment_Invoice_Amount__c != null ? sfRecord.Secondary_Shipment_Invoice_Amount__c : 0;

            // Related GOEM_SSA__c values (used for reference on UI)
            Decimal sfSsaApprovedQty = sfRecord.SSA_Request__r != null && sfRecord.SSA_Request__r.Approved_Quantity1__c != null ? sfRecord.SSA_Request__r.Approved_Quantity1__c : 0;

            // 3. EXTRACT RELEVANT JSON DATA NODES
            // Invoice
            InvoiceData matchedInvoice = null;
            if (data.invoices != null && !data.invoices.isEmpty()) {
                if (data.invoices.size() > 1) {
                    result.hasMultipleInvoices = true;
                }
                
                // Try exact match first
                if (String.isNotBlank(sfInvNum) && data.invoices.containsKey(sfInvNum)) {
                    matchedInvoice = data.invoices.get(sfInvNum);
                } 
                // Try 1P/IP alternative match
                else if (String.isNotBlank(sfInvNum)) {
                    String altNum = sfInvNum.startsWith('1P') ? sfInvNum.replaceFirst('1P', 'IP') : sfInvNum.replaceFirst('IP', '1P');
                    if (data.invoices.containsKey(altNum)) {
                        matchedInvoice = data.invoices.get(altNum);
                    }
                }

                // FALLBACK: If no exact or close match was found, pick the first available invoice
                if (matchedInvoice == null) {
                    matchedInvoice = data.invoices.values()[0];
                }
            }

            // Purchase Order
            POData bestPO = null;
            if (data.purchase_orders != null && !data.purchase_orders.isEmpty()) {
                bestPO = data.purchase_orders.values()[0]; // Default to first
                for (POData po : data.purchase_orders.values()) {
                    if (po.rating == sfRating) { bestPO = po; break; }
                }
            }

            // Project Costing
            CostingData bestCost = null;
            if (data.project_costing != null && !data.project_costing.isEmpty()) {
                bestCost = data.project_costing.values()[0]; // Default to first
                for (CostingData cost : data.project_costing.values()) {
                    if (cost.rating == sfRating) { bestCost = cost; break; }
                }
            }

            // Presence checks
            Boolean isPoPresent = bestPO != null;
            Boolean isCostPresent = bestCost != null;
            Boolean isInvPresent = matchedInvoice != null;

            // 4. TWO-LEVEL MATCHING LOGIC (JSON Internal Check -> Salesforce Check)

            // ---- INVOICE MATCHES ----
            // Adding null check for sfInvNum to prevent null pointer exceptions if the field is blank in SF
            Boolean invMatch = isInvPresent && String.isNotBlank(sfInvNum) && sfInvNum.equalsIgnoreCase(matchedInvoice.invoice_number);
            Boolean custMatch = isInvPresent && sfCust.equalsIgnoreCase(matchedInvoice.customer_name);
            Boolean esnMatch = isInvPresent && sfESN.equalsIgnoreCase(matchedInvoice.esn_number);
            Boolean invRatMatch = isInvPresent
                && (!isPoPresent || matchedInvoice.rating == bestPO.rating)
                && (!isCostPresent || matchedInvoice.rating == bestCost.rating)
                && (matchedInvoice.rating == sfRating);

            // Invoice Quantity is always treated as true since it's 1.
            Boolean invQtyMatch = isInvPresent;

            // Checking against Payment Request Secondary Shipment Invoice Amount
            Boolean invAmtMatch = isInvPresent
                && (!isPoPresent || cleanAmount(matchedInvoice.total_amount) == cleanAmount(bestPO.basic_price))
                && (!isCostPresent || cleanAmount(matchedInvoice.total_amount) == cleanAmount(bestCost.target_price))
                && (cleanAmount(matchedInvoice.total_amount) == sfPaymentReqAmount);

            // ---- PO MATCHES ----
            Boolean poRatMatch = isPoPresent
                && (!isInvPresent || bestPO.rating == matchedInvoice.rating)
                && (!isCostPresent || bestPO.rating == bestCost.rating)
                && (bestPO.rating == sfRating);

            // PO Quantity only compares to Cost Sheet
            Boolean poQtyMatch = isPoPresent
                && (!isCostPresent || cleanAmount(bestPO.quantity) == cleanAmount(bestCost.quantity));

            // Checking against Payment Request Secondary Shipment Invoice Amount
            Boolean poAmtMatch = isPoPresent
                && (!isInvPresent || cleanAmount(bestPO.basic_price) == cleanAmount(matchedInvoice.total_amount))
                && (!isCostPresent || cleanAmount(bestPO.basic_price) == cleanAmount(bestCost.target_price))
                && (cleanAmount(bestPO.basic_price) == sfPaymentReqAmount);

            // ---- COST MATCHES ----
            Boolean costRatMatch = isCostPresent
                && (!isInvPresent || bestCost.rating == matchedInvoice.rating)
                && (!isPoPresent || bestCost.rating == bestPO.rating)
                && (bestCost.rating == sfRating);

            // Cost Quantity only compares to PO
            Boolean costQtyMatch = isCostPresent
                && (!isPoPresent || cleanAmount(bestCost.quantity) == cleanAmount(bestPO.quantity));

            // Checking against Payment Request Secondary Shipment Invoice Amount
            Boolean costAmtMatch = isCostPresent
                && (!isInvPresent || cleanAmount(bestCost.target_price) == cleanAmount(matchedInvoice.total_amount))
                && (!isPoPresent || cleanAmount(bestCost.target_price) == cleanAmount(bestPO.basic_price))
                && (cleanAmount(bestCost.target_price) == sfPaymentReqAmount);

            // 5. ASSIGN UI FIELDS

            // --- PO SECTION ---
            if (isPoPresent) {
                result.poFields.add(new FieldResult('Quantity', String.valueOf(sfSsaApprovedQty), bestPO.quantity, poQtyMatch));
                result.poFields.add(new FieldResult('Basic Price', String.valueOf(sfPaymentReqAmount), bestPO.basic_price, poAmtMatch));
                result.poFields.add(new FieldResult('Rating', sfRating, bestPO.rating, poRatMatch));
                if (!poQtyMatch || !poAmtMatch || !poRatMatch) result.poHasMismatch = true;
            } else {
                result.poHasMismatch = true;
                result.poFields.add(new FieldResult('PO Data', 'Expected PO Details', 'No PO found in document', false));
            }

            // --- COSTING SECTION ---
            if (isCostPresent) {
                result.costFields.add(new FieldResult('Quantity', String.valueOf(sfSsaApprovedQty), bestCost.quantity, costQtyMatch));
                result.costFields.add(new FieldResult('Target Price', String.valueOf(sfPaymentReqAmount), bestCost.target_price, costAmtMatch));
                result.costFields.add(new FieldResult('Rating', sfRating, bestCost.rating, costRatMatch));
                if (!costQtyMatch || !costAmtMatch || !costRatMatch) result.costHasMismatch = true;
            } else {
                result.costHasMismatch = true;
                result.costFields.add(new FieldResult('Costing Data', 'Expected Cost Details', 'No Cost Sheet found in document', false));
            }

            // --- INVOICE SECTION ---
            if (isInvPresent) {
                result.invFields.add(new FieldResult('Invoice Number', sfInvNum != null ? sfInvNum : '', matchedInvoice.invoice_number, invMatch));
                result.invFields.add(new FieldResult('Customer Name', sfCust, matchedInvoice.customer_name, custMatch));
                result.invFields.add(new FieldResult('ESN Number', sfESN, matchedInvoice.esn_number, esnMatch));
                // Shows expected Invoice quantity as '1' on the UI since it is always 1
                result.invFields.add(new FieldResult('Quantity', '1', matchedInvoice.quantity, invQtyMatch));
                result.invFields.add(new FieldResult('Invoice Amount', String.valueOf(sfPaymentReqAmount), matchedInvoice.total_amount, invAmtMatch));
                result.invFields.add(new FieldResult('KVA Rating', sfRating, matchedInvoice.rating, invRatMatch));
                if (!invMatch || !custMatch || !esnMatch || !invQtyMatch || !invAmtMatch || !invRatMatch) result.invHasMismatch = true;
            } else {
                result.invHasMismatch = true;
                result.invFields.add(new FieldResult('Invoice Data', sfInvNum != null ? sfInvNum : '', 'Invoice not found in document', false));
            }

            // 6. FALLBACK ACCURACY CALCULATION
            if (!hasAccuracyInJson) {
                List<FieldResult> allFields = new List<FieldResult>();
                allFields.addAll(result.poFields);
                allFields.addAll(result.costFields);
                allFields.addAll(result.invFields);

                Integer totalFields = allFields.size();
                Integer matchedFields = 0;
                for (FieldResult fr : allFields) {
                    if (fr.isMatched) matchedFields++;
                }
                result.accuracyPercentage = totalFields > 0 ? Math.round(((Decimal)matchedFields / totalFields) * 100) : 0;
            }

        } catch (Exception e) {
            result.hasError = true;
            result.errorMessage = 'Processing Error: ' + e.getMessage() + ' on line ' + e.getLineNumber();
        }

        return result;
    }

    @AuraEnabled
    public static void linkDocumentToPaymentRequest(Id paymentRequestId, Id contentDocumentId) {
        if (paymentRequestId == null || contentDocumentId == null) {
            throw new AuraHandledException('Payment Request ID and Document ID cannot be null.');
        }

        // Link the uploaded document directly to the Payment Request
        List<ContentDocumentLink> existingLinks = [
            SELECT Id FROM ContentDocumentLink 
            WHERE ContentDocumentId = :contentDocumentId 
            AND LinkedEntityId = :paymentRequestId LIMIT 1
        ];
        
        if (existingLinks.isEmpty()) {
            insert new ContentDocumentLink(
                ContentDocumentId = contentDocumentId,
                LinkedEntityId = paymentRequestId,
                ShareType = 'V',
                Visibility = 'AllUsers'
            );
        }
    }

    // --- Links the already-uploaded file to the record ONLY at the moment the user clicks Keep. ---
    @AuraEnabled
    public static void saveInvoiceJson(Id recordId, Id contentDocumentId, String jsonPayload) {
        try {
            GOEM_SSA_Payment_Request__c recordToUpdate = new GOEM_SSA_Payment_Request__c(
                Id = recordId,
                Invoice__c = jsonPayload
            );

            // Bypass duplicate rules on save
            Database.DMLOptions dmlOptions = new Database.DMLOptions();
            dmlOptions.DuplicateRuleHeader.allowSave = true;
            dmlOptions.DuplicateRuleHeader.runAsCurrentUser = true;
            dmlOptions.optAllOrNone = true;

            Database.SaveResult sr = Database.update(recordToUpdate, dmlOptions);

            if (!sr.isSuccess()) {
                String errorMsg = '';
                for (Database.Error err : sr.getErrors()) {
                    errorMsg += err.getMessage() + ' ';
                }
                throw new AuraHandledException('Save failed: ' + errorMsg);
            }

            // Only now attach the file to the record, so it never appears
            // under Notes & Attachments unless the user actually clicked Keep.
            if (contentDocumentId != null) {
                List<ContentDocumentLink> existingLinks = [
                    SELECT Id FROM ContentDocumentLink
                    WHERE ContentDocumentId = :contentDocumentId AND LinkedEntityId = :recordId
                    LIMIT 1
                ];
                if (existingLinks.isEmpty()) {
                    insert new ContentDocumentLink(
                        ContentDocumentId = contentDocumentId,
                        LinkedEntityId = recordId,
                        ShareType = 'V',
                        Visibility = 'AllUsers'
                    );
                }
            }
        } catch (Exception e) {
            throw new AuraHandledException('Error saving invoice JSON: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static void deleteDocument(Id contentDocumentId) {
        if (contentDocumentId == null) {
            throw new AuraHandledException('No document to delete.');
        }

        List<ContentDocument> docs = [SELECT Id FROM ContentDocument WHERE Id = :contentDocumentId];
        if (docs.isEmpty()) {
            throw new AuraHandledException('Document not found, or you do not have permission to delete it.');
        }

        try {
            delete docs;
        } catch (Exception e) {
            throw new AuraHandledException('Could not delete document: ' + e.getMessage());
        }
    }

    private static Decimal cleanAmount(String raw) {
        if (String.isBlank(raw)) return 0;
        String cleaned = raw.replaceAll('[^0-9\\.]', '');
        try { return Decimal.valueOf(cleaned); } catch (Exception e) { return 0; }
    }

    private static String extractJsonBlock(String raw) {
        if (String.isBlank(raw)) return null;

        Integer startIdx = raw.indexOf('{');
        if (startIdx == -1) return null;

        Integer depth = 0;
        Boolean inString = false;
        Boolean escapeNext = false;

        for (Integer i = startIdx; i < raw.length(); i++) {
            String ch = raw.substring(i, i + 1);

            if (escapeNext) {
                escapeNext = false;
                continue;
            }

            if (ch == '\\') {
                escapeNext = true;
                continue;
            }

            if (ch == '"') {
                inString = !inString;
                continue;
            }

            if (inString) continue;

            if (ch == '{') {
                depth++;
            } else if (ch == '}') {
                depth--;
                if (depth == 0) {
                    return raw.substring(startIdx, i + 1).trim();
                }
            }
        }

        return null; // Braces never balanced out
    }
}