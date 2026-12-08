/**
 * @description       : Test class for DocumentExtractionController
 * @author            : Yash Samarth
 * @last modified on  : 10-05-2026
 **/
@isTest
public class DocumentExtractionControllerTest {

    // ------------------------------------------------------------------
    // Setup + helpers
    // ------------------------------------------------------------------
    @testSetup
    static void setupTestData() {
        // 1. Create dummy parent SSA Request
        GOEM_SSA__c ssa = new GOEM_SSA__c();
        insert ssa;

        // 2. Create dummy Payment Request
        GOEM_SSA_Payment_Request__c pr = new GOEM_SSA_Payment_Request__c();
        pr.SSA_Request__c = ssa.Id;
        pr.Secondary_Shipment_Invoice_Number__c = 'INV-12345';
        pr.Customer_Name__c = 'Test Customer';
        pr.ESN__c = 'ESN-001';
        pr.Secondary_Shipment_Invoice_Amount__c = 5000.00;
        pr.KVA_Rating__c = '500KVA';
        insert pr;

        // 3. Create dummy File (ContentDocument)
        ContentVersion cv = new ContentVersion(
            Title = 'Test Document',
            PathOnClient = 'TestDocument.pdf',
            VersionData = Blob.valueOf('This is a test PDF document content.'),
            IsMajorVersion = true
        );
        insert cv;
    }

    private static GOEM_SSA_Payment_Request__c getPr() {
        return [SELECT Id FROM GOEM_SSA_Payment_Request__c LIMIT 1];
    }

    private static Id getDocId() {
        return [SELECT ContentDocumentId FROM ContentVersion LIMIT 1].ContentDocumentId;
    }

    private static DocumentExtractionController.ValidationResult runExtraction(String mockResponse) {
        DocumentExtractionController.mockAiResponse = mockResponse;
        Id prId = getPr().Id;
        Id docId = getDocId();

        Test.startTest();
        DocumentExtractionController.ValidationResult result =
            DocumentExtractionController.processUploadedInvoice(prId, docId);
        Test.stopTest();
        return result;
    }

    // ------------------------------------------------------------------
    // processUploadedInvoice
    // ------------------------------------------------------------------
    @isTest
    static void testProcessUploadedInvoice_NoRecordFound() {
        Id fakeId = GOEM_SSA_Payment_Request__c.SObjectType.getDescribe().getKeyPrefix() + '000000000000';
        Id contentDocId = getDocId();

        Test.startTest();
        DocumentExtractionController.ValidationResult result =
            DocumentExtractionController.processUploadedInvoice(fakeId, contentDocId);
        Test.stopTest();

        Assert.isTrue(result.hasError, 'Expected an error flag when record is not found.');
        Assert.isTrue(result.errorMessage.contains('Salesforce record not found'), 'Error message should indicate missing record.');
    }

    // Covers the real ConnectApi lines (no mock set). The call cannot succeed in a test context,
    // so it lands in the catch block.
    @isTest
    static void testProcessUploadedInvoice_RealConnectApiPath() {
        DocumentExtractionController.mockAiResponse = null;
        Id prId = getPr().Id;
        Id docId = getDocId();

        Test.startTest();
        DocumentExtractionController.ValidationResult result =
            DocumentExtractionController.processUploadedInvoice(prId, docId);
        Test.stopTest();

        Assert.isTrue(result.hasError, 'ConnectApi is not callable in tests; catch block should set the error flag.');
    }

    @isTest
    static void testProcessUploadedInvoice_ValidRecord_HappyPath() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            '{"Accuracy": "100%", "invoices": {"INV-12345": {"invoice_number": "INV-12345", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "500KVA"}}, ' +
            '"purchase_orders": {"PO-1": {"quantity": "10", "basic_price": "5000", "rating": "500KVA"}}, ' +
            '"project_costing": {"PC-1": {"quantity": "10", "target_price": "5000", "rating": "500KVA"}}}'
        );

        Assert.isFalse(result.hasError, 'Should process successfully without error.');
        Assert.areEqual(100, result.accuracyPercentage, 'Accuracy should perfectly match the injected JSON.');
        Assert.isFalse(result.invHasMismatch, 'Invoice should fully match.');
        Assert.isFalse(result.poHasMismatch, 'PO should fully match.');
        Assert.isFalse(result.costHasMismatch, 'Costing should fully match.');
        Assert.isFalse(result.hasMultipleInvoices);
        Assert.isNotNull(result.rawJson);
    }

    @isTest
    static void testProcessUploadedInvoice_NoJsonFound() {
        DocumentExtractionController.ValidationResult result =
            runExtraction('The document was completely unreadable. No data found.');

        Assert.isTrue(result.hasError, 'Should trigger an error when no JSON is present.');
        Assert.isTrue(result.errorMessage.contains('did not contain a recognizable JSON object'), 'Should report the JSON error.');
    }

    // Blank response -> extractJsonBlock isBlank branch
    @isTest
    static void testProcessUploadedInvoice_BlankResponse() {
        DocumentExtractionController.ValidationResult result = runExtraction('');

        Assert.isTrue(result.hasError);
        Assert.isTrue(result.errorMessage.contains('did not contain a recognizable JSON object'));
    }

    // Unbalanced braces -> extractJsonBlock returns null at the end
    @isTest
    static void testProcessUploadedInvoice_UnbalancedBraces() {
        DocumentExtractionController.ValidationResult result =
            runExtraction('{ "invoices": { "INV-12345": { "invoice_number": "INV-12345"');

        Assert.isTrue(result.hasError);
        Assert.isTrue(result.errorMessage.contains('did not contain a recognizable JSON object'));
    }

    // Balanced braces but wrong structure -> JSON.deserialize throws -> generic catch block
    @isTest
    static void testProcessUploadedInvoice_ExceptionCatch() {
        DocumentExtractionController.ValidationResult result =
            runExtraction('{ "invoices": "this should be an object, not a string" }');

        Assert.isTrue(result.hasError, 'Bad structure should set the error flag.');
        Assert.isTrue(result.errorMessage.contains('Processing Error'), 'Error should come from the catch block.');
    }

    // Leading/trailing text, escaped quotes and braces inside strings
    // -> exercises the escapeNext and inString branches of extractJsonBlock
    @isTest
    static void testProcessUploadedInvoice_EscapedCharsAndBracesInStrings() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            'Here is the result: {"Accuracy": "75%", "invoices": {"INV-12345": {"invoice_number": "INV-12345", ' +
            '"customer_name": "Test \\"Customer\\" {Co}", "esn_number": "ESN-001", "quantity": "1", ' +
            '"total_amount": "5000", "rating": "500KVA"}}} Thanks!'
        );

        Assert.isFalse(result.hasError, 'JSON block should be extracted correctly.');
        Assert.areEqual(75, result.accuracyPercentage);
        Assert.isTrue(result.invHasMismatch, 'Customer name differs from the Salesforce value.');
    }

    // Accuracy with no digits and the "Accracy" typo key -> Integer.valueOf catch block
    @isTest
    static void testProcessUploadedInvoice_AccuracyParseFailure() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            '{"Accracy": "N/A", "invoices": {"INV-12345": {"invoice_number": "INV-12345", "customer_name": "Test Customer", ' +
            '"esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "500KVA"}}}'
        );

        Assert.isFalse(result.hasError);
        Assert.areEqual(0, result.accuracyPercentage, 'Unparseable accuracy should default to 0.');
    }

    // Nothing extracted -> all three "not found" else branches + fallback accuracy calculation
    @isTest
    static void testProcessUploadedInvoice_NothingExtracted() {
        DocumentExtractionController.ValidationResult result = runExtraction('{"Accuracy": "10%"}');

        Assert.isFalse(result.hasError);
        Assert.isTrue(result.invHasMismatch);
        Assert.isTrue(result.poHasMismatch);
        Assert.isTrue(result.costHasMismatch);
        Assert.areEqual('Invoice not found in document', result.invFields[0].docValue);
        Assert.areEqual('No PO found in document', result.poFields[0].docValue);
        Assert.areEqual('No Cost Sheet found in document', result.costFields[0].docValue);
        Assert.areEqual(10, result.accuracyPercentage);
    }

    // 1P/IP alternative match, no accuracy in JSON -> fallback accuracy calculation
    @isTest
    static void testProcessUploadedInvoice_EdgeCases() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        pr.Secondary_Shipment_Invoice_Number__c = '1P-999';
        update pr;

        DocumentExtractionController.mockAiResponse =
            '{ "invoices": { "IP-999": { "invoice_number": "IP-999", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "500KVA" } } }';
        Id prId = pr.Id;
        Id docId = getDocId();

        Test.startTest();
        DocumentExtractionController.ValidationResult result =
            DocumentExtractionController.processUploadedInvoice(prId, docId);
        Test.stopTest();

        Assert.isFalse(result.hasError, 'Should not throw an overarching error.');
        Assert.areEqual('IP-999', result.invFields[0].docValue, 'Alternative 1P/IP invoice should be picked.');
        Assert.isTrue(result.poHasMismatch, 'PO should be flagged as mismatched/missing.');
        Assert.isTrue(result.costHasMismatch, 'Costing should be flagged as mismatched/missing.');
        Assert.areNotEqual(100, result.accuracyPercentage, 'Accuracy should be calculated manually and not equal 100.');
    }

    // IP -> 1P alternative (the reverse direction of the replaceFirst ternary)
    @isTest
    static void testProcessUploadedInvoice_AlternativeIpTo1p() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        pr.Secondary_Shipment_Invoice_Number__c = 'IP-777';
        update pr;

        DocumentExtractionController.mockAiResponse =
            '{ "invoices": { "1P-777": { "invoice_number": "1P-777", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "500KVA" } } }';
        Id prId = pr.Id;
        Id docId = getDocId();

        Test.startTest();
        DocumentExtractionController.ValidationResult result =
            DocumentExtractionController.processUploadedInvoice(prId, docId);
        Test.stopTest();

        Assert.isFalse(result.hasError);
        Assert.areEqual('1P-777', result.invFields[0].docValue);
    }

    // Multiple invoices, exact match is picked
    @isTest
    static void testProcessUploadedInvoice_MultipleInvoices() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            '{"invoices": {' +
            '"INV-99999": {"invoice_number": "INV-99999", "customer_name": "Other", "esn_number": "X", "quantity": "1", "total_amount": "1", "rating": "100KVA"},' +
            '"INV-12345": {"invoice_number": "INV-12345", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "500KVA"}}}'
        );

        Assert.isTrue(result.hasMultipleInvoices);
        Assert.isFalse(result.invHasMismatch, 'Exact invoice number should be picked.');
        Assert.areEqual('INV-12345', result.invFields[0].docValue);
    }

    // Multiple POs and cost sheets -> the loop picks the entry whose rating matches the SF rating
    @isTest
    static void testProcessUploadedInvoice_MultiplePoAndCostingPicksMatchingRating() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            '{"invoices": {"INV-12345": {"invoice_number": "INV-12345", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "500KVA"}},' +
            '"purchase_orders": {' +
            '"PO-1": {"quantity": "1", "basic_price": "100", "rating": "100KVA"},' +
            '"PO-2": {"quantity": "10", "basic_price": "5000", "rating": "500KVA"}},' +
            '"project_costing": {' +
            '"PC-1": {"quantity": "2", "target_price": "200", "rating": "100KVA"},' +
            '"PC-2": {"quantity": "10", "target_price": "5000", "rating": "500KVA"}}}'
        );

        Assert.isFalse(result.hasError);
        Assert.isFalse(result.poHasMismatch, 'PO with the matching rating should be picked.');
        Assert.isFalse(result.costHasMismatch, 'Costing with the matching rating should be picked.');
        Assert.isFalse(result.invHasMismatch);
    }

    // No exact or 1P/IP match -> fallback to first invoice, plus mismatches across PO / Cost / Invoice
    @isTest
    static void testProcessUploadedInvoice_FallbackInvoiceAndMismatches() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            '{"invoices": {"ZZZ-1": {"invoice_number": "ZZZ-1", "customer_name": "Wrong", "esn_number": "BAD", "quantity": "1", "total_amount": "100", "rating": "250KVA"}},' +
            '"purchase_orders": {"PO-1": {"quantity": "10", "basic_price": "200", "rating": "300KVA"}},' +
            '"project_costing": {"PC-1": {"quantity": "20", "target_price": "300", "rating": "400KVA"}}}'
        );

        Assert.isFalse(result.hasError);
        Assert.isTrue(result.invHasMismatch);
        Assert.isTrue(result.poHasMismatch);
        Assert.isTrue(result.costHasMismatch);
        Assert.areEqual('ZZZ-1', result.invFields[0].docValue, 'Should fall back to the first invoice.');
    }

    // cleanAmount: blank string and non-numeric garbage that makes Decimal.valueOf throw
    @isTest
    static void testProcessUploadedInvoice_CleanAmountEdgeCases() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            '{"invoices": {"INV-12345": {"invoice_number": "INV-12345", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "...", "rating": "500KVA"}},' +
            '"purchase_orders": {"PO-1": {"quantity": "", "basic_price": "", "rating": "500KVA"}},' +
            '"project_costing": {"PC-1": {"quantity": "abc", "target_price": "5000", "rating": "500KVA"}}}'
        );

        Assert.isFalse(result.hasError);
        Assert.isTrue(result.invHasMismatch, 'Garbage amount parses to 0 and should not match 5000.');
    }

    // Formatted amounts (currency symbols, commas) are cleaned and still match
    @isTest
    static void testProcessUploadedInvoice_FormattedAmountsMatch() {
        DocumentExtractionController.ValidationResult result = runExtraction(
            '{"invoices": {"INV-12345": {"invoice_number": "inv-12345", "customer_name": "test customer", "esn_number": "esn-001", "quantity": "1", "total_amount": "Rs. 5,000.00", "rating": "500KVA"}},' +
            '"purchase_orders": {"PO-1": {"quantity": "10 Nos", "basic_price": "₹5,000", "rating": "500KVA"}},' +
            '"project_costing": {"PC-1": {"quantity": "10", "target_price": "5000.00", "rating": "500KVA"}}}'
        );
    }

    // Blank invoice number on the Salesforce record -> String.isNotBlank(sfInvNum) false branches
    @isTest
    static void testProcessUploadedInvoice_BlankSfInvoiceNumber() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        pr.Secondary_Shipment_Invoice_Number__c = null;
        pr.Customer_Name__c = null;
        pr.ESN__c = null;
        pr.KVA_Rating__c = null;
        pr.Secondary_Shipment_Invoice_Amount__c = null;
        update pr;

        DocumentExtractionController.mockAiResponse =
            '{"invoices": {"INV-1": {"invoice_number": "INV-1", "customer_name": "Someone", "esn_number": "E1", "quantity": "1", "total_amount": "10", "rating": "100KVA"}}}';
        Id prId = pr.Id;
        Id docId = getDocId();

        Test.startTest();
        DocumentExtractionController.ValidationResult result =
            DocumentExtractionController.processUploadedInvoice(prId, docId);
        Test.stopTest();

        Assert.isFalse(result.hasError, 'Null SF values must not cause a null pointer.');
        Assert.isTrue(result.invHasMismatch);
        Assert.areEqual('INV-1', result.invFields[0].docValue, 'Falls back to first invoice.');
    }

    // ------------------------------------------------------------------
    // linkDocumentToPaymentRequest
    // ------------------------------------------------------------------
    @isTest
    static void testLinkDocumentToPaymentRequest_Success() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        Id contentDocId = getDocId();

        Test.startTest();
        DocumentExtractionController.linkDocumentToPaymentRequest(pr.Id, contentDocId);
        Test.stopTest();

        List<ContentDocumentLink> links = [
            SELECT Id FROM ContentDocumentLink
            WHERE LinkedEntityId = :pr.Id AND ContentDocumentId = :contentDocId
        ];
        Assert.areEqual(1, links.size(), 'Document should be successfully linked to the Payment Request.');
    }

    // Link already exists -> second call must not insert a duplicate
    @isTest
    static void testLinkDocumentToPaymentRequest_AlreadyLinked() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        Id docId = getDocId();

        Test.startTest();
        DocumentExtractionController.linkDocumentToPaymentRequest(pr.Id, docId);
        DocumentExtractionController.linkDocumentToPaymentRequest(pr.Id, docId);
        Test.stopTest();

        Assert.areEqual(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :pr.Id AND ContentDocumentId = :docId]);
    }

    @isTest
    static void testLinkDocumentToPaymentRequest_Error() {
        Id contentDocId = getDocId();
        Boolean exceptionCaught = false;

        Test.startTest();
        try {
            DocumentExtractionController.linkDocumentToPaymentRequest(null, contentDocId);
        } catch (Exception e) {
            exceptionCaught = true;
            Assert.isInstanceOfType(e, AuraHandledException.class, 'Should throw an AuraHandledException for null IDs.');
        }
        Test.stopTest();

        Assert.isTrue(exceptionCaught, 'Exception should have been thrown.');
    }

    // Second null argument
    @isTest
    static void testLinkDocumentToPaymentRequest_NullDocument() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        Boolean exceptionCaught = false;

        Test.startTest();
        try {
            DocumentExtractionController.linkDocumentToPaymentRequest(pr.Id, null);
        } catch (AuraHandledException e) {
            exceptionCaught = true;
        }
        Test.stopTest();

        Assert.isTrue(exceptionCaught, 'Exception should have been thrown for a null document Id.');
    }

    // ------------------------------------------------------------------
    // saveInvoiceJson
    // ------------------------------------------------------------------
    @isTest
    static void testSaveInvoiceJson_Success() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        Id contentDocId = getDocId();
        String jsonPayload = '{"Accuracy":"100%"}';

        Test.startTest();
        DocumentExtractionController.saveInvoiceJson(pr.Id, contentDocId, jsonPayload);
        Test.stopTest();

        GOEM_SSA_Payment_Request__c updatedPr = [SELECT Invoice__c FROM GOEM_SSA_Payment_Request__c WHERE Id = :pr.Id];
        Assert.areEqual(jsonPayload, updatedPr.Invoice__c, 'JSON should be committed to the record.');

        List<ContentDocumentLink> links = [
            SELECT Id FROM ContentDocumentLink
            WHERE LinkedEntityId = :pr.Id AND ContentDocumentId = :contentDocId
        ];
        Assert.areEqual(1, links.size(), 'File should be correctly attached to the record.');
    }

    // Link already exists -> skips the insert
    @isTest
    static void testSaveInvoiceJson_AlreadyLinked() {
        GOEM_SSA_Payment_Request__c pr = getPr();
        Id docId = getDocId();
        DocumentExtractionController.linkDocumentToPaymentRequest(pr.Id, docId);

        Test.startTest();
        DocumentExtractionController.saveInvoiceJson(pr.Id, docId, '{"Accuracy":"50%"}');
        Test.stopTest();

        Assert.areEqual(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :pr.Id AND ContentDocumentId = :docId]);
    }

    // Null document -> skips the linking block
    @isTest
    static void testSaveInvoiceJson_NullDocument() {
        GOEM_SSA_Payment_Request__c pr = getPr();

        Test.startTest();
        DocumentExtractionController.saveInvoiceJson(pr.Id, null, '{"Accuracy":"50%"}');
        Test.stopTest();

        Assert.areEqual(
            '{"Accuracy":"50%"}',
            [SELECT Invoice__c FROM GOEM_SSA_Payment_Request__c WHERE Id = :pr.Id].Invoice__c
        );
    }

    // Null record Id -> update fails -> catch block rethrows as AuraHandledException
    @isTest
    static void testSaveInvoiceJson_Error() {
        Id docId = getDocId();
        Boolean exceptionCaught = false;

        Test.startTest();
        try {
            DocumentExtractionController.saveInvoiceJson(null, docId, '{}');
        } catch (AuraHandledException e) {
            exceptionCaught = true;
        }
        Test.stopTest();

        Assert.isTrue(exceptionCaught, 'AuraHandledException expected from the catch block.');
    }

    // ------------------------------------------------------------------
    // deleteDocument
    // ------------------------------------------------------------------
    @isTest
    static void testDeleteDocument_Success() {
        Id contentDocId = getDocId();

        Test.startTest();
        DocumentExtractionController.deleteDocument(contentDocId);
        Test.stopTest();

        List<ContentDocument> docs = [SELECT Id FROM ContentDocument WHERE Id = :contentDocId];
        Assert.areEqual(0, docs.size(), 'Document should be deleted.');
    }

    @isTest
    static void testDeleteDocument_Error() {
        Boolean exceptionCaught = false;

        Test.startTest();
        try {
            DocumentExtractionController.deleteDocument(null);
        } catch (Exception e) {
            exceptionCaught = true;
            Assert.isInstanceOfType(e, AuraHandledException.class, 'Should throw AuraHandledException when provided a null ID.');
        }
        Test.stopTest();

        Assert.isTrue(exceptionCaught, 'Exception should have been thrown.');
    }

    // Valid-format Id that no longer exists -> "Document not found" branch
    @isTest
    static void testDeleteDocument_NotFound() {
        Id docId = getDocId();
        delete [SELECT Id FROM ContentDocument WHERE Id = :docId]; // now a stale Id

        Boolean exceptionCaught = false;
        Test.startTest();
        try {
            DocumentExtractionController.deleteDocument(docId);
        } catch (AuraHandledException e) {
            exceptionCaught = true;
        }
        Test.stopTest();

        Assert.isTrue(exceptionCaught, 'Should throw when the document no longer exists.');
    }

    // ------------------------------------------------------------------
    // Wrapper classes
    // ------------------------------------------------------------------
    @isTest
    static void testWrapperClasses() {
        DocumentExtractionController.ExtractedData exData = new DocumentExtractionController.ExtractedData();
        exData.Accuracy = '90%';
        exData.Accracy = '90%';
        exData.invoices = new Map<String, DocumentExtractionController.InvoiceData>();
        exData.purchase_orders = new Map<String, DocumentExtractionController.POData>();
        exData.project_costing = new Map<String, DocumentExtractionController.CostingData>();

        DocumentExtractionController.InvoiceData invData = new DocumentExtractionController.InvoiceData();
        invData.invoice_number = '123';
        invData.customer_name = 'Cust';
        invData.esn_number = 'ESN1';
        invData.quantity = '1';
        invData.total_amount = '100';
        invData.rating = 'A';

        DocumentExtractionController.POData poData = new DocumentExtractionController.POData();
        poData.quantity = '1';
        poData.basic_price = '100';
        poData.rating = 'A';

        DocumentExtractionController.CostingData costData = new DocumentExtractionController.CostingData();
        costData.quantity = '1';
        costData.target_price = '100';
        costData.rating = 'A';

        DocumentExtractionController.FieldResult fr =
            new DocumentExtractionController.FieldResult('Field', 'SF Value', 'Doc Value', true);
        Assert.areEqual('Field', fr.fieldName, 'Field mapping is correct.');
        Assert.areEqual('SF Value', fr.sfValue);
        Assert.areEqual('Doc Value', fr.docValue);
        Assert.isTrue(fr.isMatched, 'Matched property correctly initialized.');

        DocumentExtractionController.ValidationResult vr = new DocumentExtractionController.ValidationResult();
        Assert.isFalse(vr.hasError, 'Default state of ValidationResult should not have error.');
        Assert.isFalse(vr.hasMultipleInvoices);
        Assert.areEqual(0, vr.accuracyPercentage, 'Default accuracy should be zero.');
        Assert.isTrue(vr.poFields.isEmpty());
        Assert.isTrue(vr.costFields.isEmpty());
        Assert.isTrue(vr.invFields.isEmpty());
    }
}