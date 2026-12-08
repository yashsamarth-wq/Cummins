/**
 * @description      : Controller class for fetching, displaying, and validating previously saved 
 *                     AI-extracted JSON invoice data on a Payment Request record. It parses the 
 *                     stored JSON payload and strictly compares the extracted ESN and KVA Rating 
 *                     values against the Salesforce record to flag mismatches. It also provides 
 *                     functionality to manually update and save the JSON payload to the record.
 * @author           : Yash Samarth
 * @last modified on : 10-01-2026
 **/
public with sharing class StoredInvoiceViewerController {

    // --- JSON WRAPPER CLASSES ---
    public class ExtractedData {
        public Map<String, InvoiceData> invoices;
        public Map<String, POData> purchase_orders;
        public Map<String, CostingData> project_costing;
        public Decimal accuracy; 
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
        public String quantity; 
        public String target_price;
        public String rating;
    }

    // --- UI WRAPPER CLASSES ---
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

    public class StoredInvoiceResult {
        @AuraEnabled public List<FieldResult> poFields { get; set; }
        @AuraEnabled public List<FieldResult> costFields { get; set; }
        @AuraEnabled public List<FieldResult> invFields { get; set; }
        
        @AuraEnabled public Boolean poHasMismatch { get; set; }
        @AuraEnabled public Boolean costHasMismatch { get; set; }
        @AuraEnabled public Boolean invHasMismatch { get; set; }

        @AuraEnabled public Boolean hasData { get; set; }
        @AuraEnabled public Boolean hasError { get; set; }
        @AuraEnabled public String errorMessage { get; set; }
        @AuraEnabled public Integer accuracyPercentage { get; set; }

        public StoredInvoiceResult() {
            this.poFields = new List<FieldResult>();
            this.costFields = new List<FieldResult>();
            this.invFields = new List<FieldResult>();
            
            this.poHasMismatch = false;
            this.costHasMismatch = false;
            this.invHasMismatch = false;
            
            this.hasData = false;
            this.hasError = false;
            this.accuracyPercentage = 0;
        }
    }

    // --- FETCH & VALIDATE STORED INVOICE JSON ---
    @AuraEnabled(cacheable=true)
    public static StoredInvoiceResult getStoredInvoiceDetails(Id recordId) {
        StoredInvoiceResult result = new StoredInvoiceResult();

        try {
            List<GOEM_SSA_Payment_Request__c> requests = [
                SELECT Secondary_Shipment_Invoice_Number__c, Customer_Name__c, ESN__c, 
                       Quantity_ESN__c, Secondary_Shipment_Invoice_Amount__c, KVA_Rating__c, 
                       Invoice__c, SSA_Request__c,
                       SSA_Request__r.Target_Value_Unit_Line__c, 
                       SSA_Request__r.Approved_Quantity1__c
                FROM GOEM_SSA_Payment_Request__c 
                WHERE Id = :recordId LIMIT 1
            ];

            if (requests.isEmpty()) {
                result.hasError = true;
                result.errorMessage = 'Salesforce record not found.';
                return result;
            }

            GOEM_SSA_Payment_Request__c sfRecord = requests[0];

            if (String.isBlank(sfRecord.Invoice__c) || sfRecord.Invoice__c == '{}') {
                result.hasData = false;
                return result;
            }

            ExtractedData data = (ExtractedData) JSON.deserialize(sfRecord.Invoice__c, ExtractedData.class);
            result = validateData(sfRecord, data);
            result.hasData = true;

        } catch (Exception e) {
            result.hasError = true;
            result.errorMessage = 'Error loading document details: ' + e.getMessage();
        }

        return result;
    }

    // --- SAVE JSON TO RECORD ---
    @AuraEnabled
    public static void saveInvoiceJson(Id recordId, String jsonPayload) {
        try {
            GOEM_SSA_Payment_Request__c recordToUpdate = new GOEM_SSA_Payment_Request__c(
                Id = recordId,
                Invoice__c = jsonPayload
            );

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
        } catch (Exception e) {
            throw new AuraHandledException('Error saving Invoice JSON: ' + e.getMessage());
        }
    }

    // --- VALIDATION & ACCURACY ENGINE ---
    private static StoredInvoiceResult validateData(GOEM_SSA_Payment_Request__c sfRecord, ExtractedData data) {
        StoredInvoiceResult result = new StoredInvoiceResult();

        // 1. SALESFORCE RECORD VALUES
        String sfInvNum = sfRecord.Secondary_Shipment_Invoice_Number__c;
        String sfCust = sfRecord.Customer_Name__c != null ? sfRecord.Customer_Name__c.trim() : '';
        String sfESN = sfRecord.ESN__c != null ? sfRecord.ESN__c.trim() : '';
        String sfRating = sfRecord.KVA_Rating__c != null ? sfRecord.KVA_Rating__c.trim() : '';
        
        Decimal sfSsaTargetValue = sfRecord.SSA_Request__r != null && sfRecord.SSA_Request__r.Target_Value_Unit_Line__c != null ? sfRecord.SSA_Request__r.Target_Value_Unit_Line__c : 0;
        Decimal sfSsaApprovedQty = sfRecord.SSA_Request__r != null && sfRecord.SSA_Request__r.Approved_Quantity1__c != null ? sfRecord.SSA_Request__r.Approved_Quantity1__c : 0;

        // 2. EXTRACT RELEVANT JSON DATA NODES
        // Invoice
        InvoiceData matchedInvoice = null;
        if (data.invoices != null) {
            if (data.invoices.containsKey(sfInvNum)) {
                matchedInvoice = data.invoices.get(sfInvNum);
            } else if (String.isNotBlank(sfInvNum)) {
                String altNum = sfInvNum.startsWith('1P') ? sfInvNum.replaceFirst('1P', 'IP') : sfInvNum.replaceFirst('IP', '1P');
                if (data.invoices.containsKey(altNum)) {
                    matchedInvoice = data.invoices.get(altNum);
                }
            }
            // Fallback to first invoice if key lookup doesn't match
            if (matchedInvoice == null && !data.invoices.isEmpty()) {
                matchedInvoice = data.invoices.values()[0];
            }
        }

        // Purchase Order
        POData bestPO = null;
        if (data.purchase_orders != null && !data.purchase_orders.isEmpty()) {
            bestPO = data.purchase_orders.values()[0];
            for (POData po : data.purchase_orders.values()) {
                if (String.isNotBlank(po.rating) && po.rating.equalsIgnoreCase(sfRating)) { 
                    bestPO = po; 
                    break; 
                }
            }
        }

        // Project Costing
        CostingData bestCost = null;
        if (data.project_costing != null && !data.project_costing.isEmpty()) {
            bestCost = data.project_costing.values()[0];
            for (CostingData cost : data.project_costing.values()) {
                if (String.isNotBlank(cost.rating) && cost.rating.equalsIgnoreCase(sfRating)) { 
                    bestCost = cost; 
                    break; 
                }
            }
        }

        // Presence checks
        Boolean isPoPresent = bestPO != null;
        Boolean isCostPresent = bestCost != null;
        Boolean isInvPresent = matchedInvoice != null;

        // 3. TARGETED COMPARISON LOGIC (RATING & ESN ONLY)
        
        // ---- ESN MATCHING ----
        Boolean esnMatch = isInvPresent && String.isNotBlank(sfESN) && sfESN.equalsIgnoreCase(matchedInvoice.esn_number);

        // ---- RATING MATCHING ----
        Boolean invRatMatch = isInvPresent 
            && String.isNotBlank(sfRating) 
            && sfRating.equalsIgnoreCase(matchedInvoice.rating)
            && (!isPoPresent || sfRating.equalsIgnoreCase(bestPO.rating))
            && (!isCostPresent || sfRating.equalsIgnoreCase(bestCost.rating));

        Boolean poRatMatch = isPoPresent 
            && String.isNotBlank(sfRating) 
            && sfRating.equalsIgnoreCase(bestPO.rating)
            && (!isInvPresent || sfRating.equalsIgnoreCase(matchedInvoice.rating))
            && (!isCostPresent || sfRating.equalsIgnoreCase(bestCost.rating));

        Boolean costRatMatch = isCostPresent 
            && String.isNotBlank(sfRating) 
            && sfRating.equalsIgnoreCase(bestCost.rating)
            && (!isInvPresent || sfRating.equalsIgnoreCase(matchedInvoice.rating))
            && (!isPoPresent || sfRating.equalsIgnoreCase(bestPO.rating));

        // Flexible values marked as true (not evaluated strictly)
        Boolean flexibleMatch = true;

        // 4. ASSIGN UI FIELDS

        // --- PO SECTION ---
        if (isPoPresent) {
            result.poFields.add(new FieldResult('Quantity', String.valueOf(sfSsaApprovedQty), bestPO.quantity, flexibleMatch));
            result.poFields.add(new FieldResult('Basic Price', String.valueOf(sfSsaTargetValue), bestPO.basic_price, flexibleMatch));
            result.poFields.add(new FieldResult('Rating', sfRating, bestPO.rating, poRatMatch));
            
            if (!poRatMatch) {
                result.poHasMismatch = true;
            }
        } else {
            result.poHasMismatch = true;
            result.poFields.add(new FieldResult('PO Data', 'Expected PO Details', 'No PO found in document', false));
        }

        // --- COSTING SECTION ---
        if (isCostPresent) {
            result.costFields.add(new FieldResult('Quantity', String.valueOf(sfSsaApprovedQty), bestCost.quantity, flexibleMatch));
            result.costFields.add(new FieldResult('Target Price', String.valueOf(sfSsaTargetValue), bestCost.target_price, flexibleMatch));
            result.costFields.add(new FieldResult('Rating', sfRating, bestCost.rating, costRatMatch));
            
            if (!costRatMatch) {
                result.costHasMismatch = true;
            }
        } else {
            result.costHasMismatch = true;
            result.costFields.add(new FieldResult('Costing Data', 'Expected Cost Details', 'No Cost Sheet found in document', false));
        }

        // --- INVOICE SECTION ---
        if (isInvPresent) {
            result.invFields.add(new FieldResult('Invoice Number', sfInvNum, matchedInvoice.invoice_number, flexibleMatch));
            result.invFields.add(new FieldResult('Customer Name', sfCust, matchedInvoice.customer_name, flexibleMatch));
            result.invFields.add(new FieldResult('ESN Number', sfESN, matchedInvoice.esn_number, esnMatch));
            result.invFields.add(new FieldResult('Quantity', String.valueOf(sfSsaApprovedQty), matchedInvoice.quantity, flexibleMatch));
            result.invFields.add(new FieldResult('Invoice Amount', String.valueOf(sfSsaTargetValue), matchedInvoice.total_amount, flexibleMatch));
            result.invFields.add(new FieldResult('KVA Rating', sfRating, matchedInvoice.rating, invRatMatch));
            
            if (!esnMatch || !invRatMatch) {
                result.invHasMismatch = true;
            }
        } else {
            result.invHasMismatch = true;
            result.invFields.add(new FieldResult('Invoice Data', sfInvNum, 'Invoice not found in document', false));
        }

        // 5. ASSIGN ACCURACY DIRECTLY FROM PROMPT JSON 
        result.accuracyPercentage = data.accuracy != null ? Integer.valueOf(data.accuracy) : 0;

        return result;
    }
}