import { LightningElement, api, wire, track } from 'lwc';
import getStoredInvoiceDetails from '@salesforce/apex/StoredInvoiceViewerController.getStoredInvoiceDetails';
import { refreshApex } from '@salesforce/apex';
import { getRecord } from 'lightning/uiRecordApi';

// Field track to detect direct updates on the record page
const FIELDS = ['GOEM_SSA_Payment_Request__c.Invoice__c'];

export default class StoredInvoiceViewer extends LightningElement {
    @api recordId;

    @track isLoading = true;
    @track hasData = false;
    @track accuracyPercentage = 0;

    @track poFields = [];
    @track costFields = [];
    @track invFields = [];

    @track poHasMismatch = false;
    @track costHasMismatch = false;
    @track invHasMismatch = false;

    @track poAlertMessage = '';
    @track costAlertMessage = '';
    @track invAlertMessage = '';

    wiredInvoiceResult; // Keeps provisioned wire reference for refreshApex

    // 1. MAIN APEX DATA WIRE
    @wire(getStoredInvoiceDetails, { recordId: '$recordId' })
    wiredInvoiceDetails(result) {
        this.wiredInvoiceResult = result;
        const { error, data } = result;

        this.isLoading = false;

        if (data && data.hasData) {
            this.hasData = true;
            this.accuracyPercentage = data.accuracyPercentage !== undefined ? data.accuracyPercentage : 0;

            this.poHasMismatch = !!data.poHasMismatch;
            this.costHasMismatch = !!data.costHasMismatch;
            this.invHasMismatch = !!data.invHasMismatch;

            this.poFields = this.formatFields(data.poFields || []);
            this.costFields = this.formatFields(data.costFields || []);
            this.invFields = this.formatFields(data.invFields || []);

            this.poAlertMessage = this.generateMismatchAlert(this.poFields);
            this.costAlertMessage = this.generateMismatchAlert(this.costFields);
            this.invAlertMessage = this.generateMismatchAlert(this.invFields);
        } else {
            this.hasData = false;
        }

        if (error) {
            console.error('Error fetching stored document details:', error);
            this.hasData = false;
        }
    }

    // 2. AUTOMATIC REAL-TIME DETECTOR FOR INVOICE__C UPDATES
    // Whenever Invoice__c changes in Salesforce, this wire triggers automatically
    @wire(getRecord, { recordId: '$recordId', fields: FIELDS })
    wiredRecordUpdate({ data, error }) {
        if (data) {
            // Automatically refresh the Apex wire cache without reloading the page
            if (this.wiredInvoiceResult) {
                this.isLoading = true;
                refreshApex(this.wiredInvoiceResult);
            }
        }
    }

    // Dynamic style for the conic-gradient circular ring
    get accuracyStyle() {
        const percentage = this.accuracyPercentage;
        let color;

        if (percentage >= 90) {
            color = '#2e844a'; // Green (90 - 100%)
        } else if (percentage >= 50) {
            color = '#c97a1a'; // Amber (50 - 89%)
        } else {
            color = '#b3241c'; // Red (< 50%)
        }

        return `background: conic-gradient(${color} ${percentage * 3.6}deg, #e3e6ec 0deg);`;
    }

    get badgeClass() {
        if (this.accuracyPercentage >= 90) {
            return 'ivw-badge ivw-badge-success';
        } else if (this.accuracyPercentage >= 50) {
            return 'ivw-badge ivw-badge-warning';
        }
        return 'ivw-badge ivw-badge-error';
    }

    get statusText() {
        return this.accuracyPercentage >= 90 ? 'VERIFIED' : 'ACTION REQUIRED';
    }

    formatFields(fieldsList) {
        if (!Array.isArray(fieldsList)) return [];

        return fieldsList.map(item => ({
            ...item,
            iconName: item.isMatched ? 'utility:success' : 'utility:error',
            iconVariant: item.isMatched ? 'success' : 'error',
            rowClass: item.isMatched ? 'ivw-val-ok' : 'ivw-val-mismatch'
        }));
    }

    generateMismatchAlert(fieldsList) {
        if (!Array.isArray(fieldsList) || fieldsList.length === 0) return '';

        const mismatchedFields = fieldsList.filter(f => !f.isMatched).map(f => f.fieldName);
        if (mismatchedFields.length > 0) {
            return `Mismatch found in: ${mismatchedFields.join(', ')}. The document values do not match the expected Salesforce records.`;
        }
        return '';
    }
}