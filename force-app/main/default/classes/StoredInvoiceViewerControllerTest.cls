/**
 * @description       : Test class for StoredInvoiceViewerController
 * @author            : Yash Samarth
 * @last modified on  : 10-01-2026
 **/
@isTest
public class StoredInvoiceViewerControllerTest {

    @testSetup
    static void setupTestData() {
        // 1. Create dummy parent SSA Request
        GOEM_SSA__c ssa = new GOEM_SSA__c();
        // Assuming Target_Value_Unit_Line__c and Approved_Quantity1__c exist
        // ssa.Target_Value_Unit_Line__c = 5000;
        // ssa.Approved_Quantity1__c = 1;
        insert ssa;
        
        // 2. Create dummy Payment Request with a standard perfect JSON Match
        GOEM_SSA_Payment_Request__c pr = new GOEM_SSA_Payment_Request__c();
        pr.SSA_Request__c = ssa.Id;
        pr.Secondary_Shipment_Invoice_Number__c = 'INV-100';
        pr.Customer_Name__c = 'Test Customer';
        pr.ESN__c = 'ESN-001';
        pr.Secondary_Shipment_Invoice_Amount__c = 5000.00;
        pr.KVA_Rating__c = '500KVA';
        
        // Valid JSON mapping to the above fields
        pr.Invoice__c = '{"accuracy": 99, "invoices": {"INV-100": {"invoice_number": "INV-100", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "500KVA"}}, "purchase_orders": {"PO-1": {"quantity": "10", "basic_price": "5000", "rating": "500KVA"}}, "project_costing": {"PC-1": {"quantity": "10", "target_price": "5000", "rating": "500KVA"}}}';
        insert pr;

        // 3. Create a second Payment Request with completely blank Invoice JSON
        GOEM_SSA_Payment_Request__c emptyPr = new GOEM_SSA_Payment_Request__c();
        emptyPr.SSA_Request__c = ssa.Id;
        emptyPr.Secondary_Shipment_Invoice_Number__c = 'INV-200';
        insert emptyPr;
    }

    @isTest
    static void testGetStoredInvoiceDetails_Success() {
        GOEM_SSA_Payment_Request__c pr = [SELECT Id FROM GOEM_SSA_Payment_Request__c WHERE Secondary_Shipment_Invoice_Number__c = 'INV-100' LIMIT 1];
        
        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result = StoredInvoiceViewerController.getStoredInvoiceDetails(pr.Id);
        Test.stopTest();
        
        Assert.isTrue(result.hasData, 'Result should have data');
        Assert.isFalse(result.hasError, 'Result should not have an error');
        Assert.isFalse(result.invHasMismatch, 'Invoice should perfectly match');
        Assert.isFalse(result.poHasMismatch, 'PO should perfectly match');
        Assert.isFalse(result.costHasMismatch, 'Costing should perfectly match');
        Assert.areEqual(99, result.accuracyPercentage, 'Accuracy percentage should match the injected JSON');
    }

    @isTest
    static void testGetStoredInvoiceDetails_NoData() {
        GOEM_SSA_Payment_Request__c emptyPr = [SELECT Id FROM GOEM_SSA_Payment_Request__c WHERE Secondary_Shipment_Invoice_Number__c = 'INV-200' LIMIT 1];
        
        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result = StoredInvoiceViewerController.getStoredInvoiceDetails(emptyPr.Id);
        Test.stopTest();
        
        Assert.isFalse(result.hasData, 'Result should recognize there is no stored JSON');
        Assert.isFalse(result.hasError, 'Blank JSON is not an error, just empty data');
    }
    
    @isTest
    static void testGetStoredInvoiceDetails_EmptyBracketJson() {
        // Covers the specific check: sfRecord.Invoice__c == '{}'
        GOEM_SSA_Payment_Request__c bracketPr = new GOEM_SSA_Payment_Request__c(
            Secondary_Shipment_Invoice_Number__c = 'INV-300',
            Invoice__c = '{}'
        );
        insert bracketPr;
        
        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result = StoredInvoiceViewerController.getStoredInvoiceDetails(bracketPr.Id);
        Test.stopTest();
        
        Assert.isFalse(result.hasData, 'Result should recognize "{}" as empty data');
        Assert.isFalse(result.hasError, '"{}" is not an error, just empty data');
    }

    @isTest
    static void testGetStoredInvoiceDetails_RecordNotFound() {
        // Generating a fake ID to cover the isEmpty() check
        Id fakeId = GOEM_SSA_Payment_Request__c.SObjectType.getDescribe().getKeyPrefix() + '000000000000';
        
        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result = StoredInvoiceViewerController.getStoredInvoiceDetails(fakeId);
        Test.stopTest();
        
        Assert.isTrue(result.hasError, 'Result should have an error if record is not found');
        Assert.isNotNull(result.errorMessage, 'Error message should be populated');
    }

    @isTest
    static void testGetStoredInvoiceDetails_ExceptionHandling() {
        GOEM_SSA_Payment_Request__c pr = [SELECT Id FROM GOEM_SSA_Payment_Request__c WHERE Secondary_Shipment_Invoice_Number__c = 'INV-100' LIMIT 1];
        
        // Inject broken JSON to trigger the catch block during JSON.deserialize
        pr.Invoice__c = '{ "broken json format...';
        update pr;

        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result = StoredInvoiceViewerController.getStoredInvoiceDetails(pr.Id);
        Test.stopTest();
        
        Assert.isTrue(result.hasError, 'Result should safely catch the deserialization error');
        Assert.isTrue(result.errorMessage.contains('Error loading document details'), 'Error message should be user-friendly');
    }

    @isTest
    static void testGetStoredInvoiceDetails_EdgeCases_AltInvoiceNumbers() {
        GOEM_SSA_Payment_Request__c pr = [SELECT Id FROM GOEM_SSA_Payment_Request__c WHERE Secondary_Shipment_Invoice_Number__c = 'INV-100' LIMIT 1];
        
        // 1. Test "1P" starting prefix transforming to "IP"
        pr.Secondary_Shipment_Invoice_Number__c = '1P-555';
        pr.ESN__c = 'BAD-ESN'; // Force an ESN mismatch
        pr.Invoice__c = '{"accuracy": 50, "invoices": {"IP-555": {"invoice_number": "IP-555", "customer_name": "Test Customer", "esn_number": "ESN-001", "quantity": "1", "total_amount": "5000", "rating": "BAD-RATING"}}}';
        update pr;

        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result1 = StoredInvoiceViewerController.getStoredInvoiceDetails(pr.Id);
        
        // 2. Test "IP" starting prefix transforming to "1P" to cover the other side of the ternary operator
        pr.Secondary_Shipment_Invoice_Number__c = 'IP-777';
        pr.Invoice__c = '{"invoices": {"1P-777": {"invoice_number": "1P-777"}}}';
        update pr;
        StoredInvoiceViewerController.StoredInvoiceResult result2 = StoredInvoiceViewerController.getStoredInvoiceDetails(pr.Id);
        Test.stopTest();
        
        Assert.isTrue(result1.hasData, 'Should successfully process the 1P to IP alternate number');
        Assert.isTrue(result1.invHasMismatch, 'Should detect the ESN mismatch');
        Assert.isTrue(result1.poHasMismatch, 'Should detect missing PO');
        Assert.isTrue(result1.costHasMismatch, 'Should detect missing Costing');
        
        Assert.isTrue(result2.hasData, 'Should successfully process the IP to 1P alternate number');
    }
    
    @isTest
    static void testGetStoredInvoiceDetails_NullFieldsAndFallbackLogic() {
        // Covers logic when Salesforce record fields are completely blank, 
        // and covers the fallback to values()[0] when map key is not found
        GOEM_SSA_Payment_Request__c pr = new GOEM_SSA_Payment_Request__c();
        pr.Secondary_Shipment_Invoice_Number__c = 'INV-UNKNOWN';
        // Omitting Customer Name, ESN, KVA Rating, and SSA_Request lookup intentionally
        pr.Invoice__c = '{"invoices": {"INV-RANDOM": {"invoice_number": "INV-RANDOM", "rating": "100KVA"}}}';
        insert pr;
        
        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result = StoredInvoiceViewerController.getStoredInvoiceDetails(pr.Id);
        Test.stopTest();
        
        Assert.isTrue(result.hasData, 'Should process successfully despite missing SF fields');
        Assert.isTrue(result.invHasMismatch, 'Mismatch expected since ESN and ratings are blank or misaligned');
        Assert.isTrue(result.poHasMismatch, 'PO node missing completely in JSON');
        Assert.isTrue(result.costHasMismatch, 'Project costing node missing completely in JSON');
    }
    
    @isTest
    static void testGetStoredInvoiceDetails_MultiNodeIterationMatch() {
        // Covers the for-loops inside validateData() that search for the correct PO/Costing rating
        GOEM_SSA_Payment_Request__c pr = new GOEM_SSA_Payment_Request__c(
            Secondary_Shipment_Invoice_Number__c = 'INV-400',
            KVA_Rating__c = 'TARGET-KVA'
        );
        String complexJson = '{' +
            '"invoices": {"INV-400": {"rating": "TARGET-KVA"}}, ' +
            '"purchase_orders": {"PO1": {"rating": "WRONG-KVA"}, "PO2": {"rating": "TARGET-KVA"}}, ' +
            '"project_costing": {"PC1": {"rating": "WRONG-KVA"}, "PC2": {"rating": "TARGET-KVA"}}' +
        '}';
        pr.Invoice__c = complexJson;
        insert pr;
        
        Test.startTest();
        StoredInvoiceViewerController.StoredInvoiceResult result = StoredInvoiceViewerController.getStoredInvoiceDetails(pr.Id);
        Test.stopTest();
        
        Assert.isFalse(result.poHasMismatch, 'Controller should loop through POs and find PO2 which matches TARGET-KVA');
        Assert.isFalse(result.costHasMismatch, 'Controller should loop through Costing and find PC2 which matches TARGET-KVA');
    }

    @isTest
    static void testSaveInvoiceJson_Success() {
        GOEM_SSA_Payment_Request__c pr = [SELECT Id FROM GOEM_SSA_Payment_Request__c WHERE Secondary_Shipment_Invoice_Number__c = 'INV-200' LIMIT 1];
        String newJson = '{"test": "data"}';

        Test.startTest();
        StoredInvoiceViewerController.saveInvoiceJson(pr.Id, newJson);
        Test.stopTest();

        GOEM_SSA_Payment_Request__c updatedPr = [SELECT Invoice__c FROM GOEM_SSA_Payment_Request__c WHERE Id = :pr.Id];
        Assert.areEqual(newJson, updatedPr.Invoice__c, 'JSON should be successfully saved to the record');
    }

    @isTest
    static void testSaveInvoiceJson_ExceptionHandling() {
        // Generating a fake ID to force a DML failure
        Id fakeId = GOEM_SSA_Payment_Request__c.SObjectType.getDescribe().getKeyPrefix() + '000000000000';
        Boolean exceptionCaught = false;
        
        Test.startTest();
        try {
            StoredInvoiceViewerController.saveInvoiceJson(fakeId, '{"test":"data"}');
        } catch (Exception e) {
            exceptionCaught = true;
            Assert.isInstanceOfType(e, AuraHandledException.class, 'Exception should be wrapped as AuraHandledException');
        }
        Test.stopTest();
        
        Assert.isTrue(exceptionCaught, 'An exception should have been thrown and caught for a bad DML operation');
    }

    @isTest
    static void testWrapperClasses() {
        // Direct instantiation to ensure 100% coverage on data structure pojos
        StoredInvoiceViewerController.ExtractedData exData = new StoredInvoiceViewerController.ExtractedData();
        exData.accuracy = 95.5;
        exData.invoices = new Map<String, StoredInvoiceViewerController.InvoiceData>();
        exData.purchase_orders = new Map<String, StoredInvoiceViewerController.POData>();
        exData.project_costing = new Map<String, StoredInvoiceViewerController.CostingData>();
        
        StoredInvoiceViewerController.InvoiceData invData = new StoredInvoiceViewerController.InvoiceData();
        invData.invoice_number = '123';
        invData.customer_name = 'Cust';
        invData.esn_number = 'ESN1';
        invData.quantity = '1';
        invData.total_amount = '100';
        invData.rating = 'A';
        
        StoredInvoiceViewerController.POData poData = new StoredInvoiceViewerController.POData();
        poData.quantity = '1';
        poData.basic_price = '100';
        poData.rating = 'A';
        
        StoredInvoiceViewerController.CostingData costData = new StoredInvoiceViewerController.CostingData();
        costData.quantity = '1';
        costData.target_price = '100';
        costData.rating = 'A';
        
        StoredInvoiceViewerController.FieldResult fr = new StoredInvoiceViewerController.FieldResult('Field', 'SF Value', 'Doc Value', true);
        Assert.areEqual('Field', fr.fieldName, 'Field properties should assign correctly');
        Assert.isTrue(fr.isMatched, 'Matched flag should be properly assigned');
        
        StoredInvoiceViewerController.StoredInvoiceResult vr = new StoredInvoiceViewerController.StoredInvoiceResult();
        Assert.isFalse(vr.hasError, 'Default initialization should have no errors');
        Assert.isFalse(vr.hasData, 'Default initialization should have no data');
    }
}