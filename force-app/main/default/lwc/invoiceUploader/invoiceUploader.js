import { LightningElement, api, track } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import processUploadedInvoice from '@salesforce/apex/DocumentExtractionController.processUploadedInvoice';
import saveInvoiceJson from '@salesforce/apex/DocumentExtractionController.saveInvoiceJson';
import deleteDocument from '@salesforce/apex/DocumentExtractionController.deleteDocument';
//import linkDocumentToSSARequest from '@salesforce/apex/DocumentExtractionController.linkDocumentToSSARequest';
import linkDocumentToSSARequest from '@salesforce/apex/DocumentExtractionController.linkDocumentToPaymentRequest';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';

export default class InvoiceUploader extends LightningElement {
    @api recordId;

    @track isLoading = false;
    @track showResults = false;

    @track poFields = [];
    @track costFields = [];
    @track invFields = [];

    @track poHasMismatch = false;
    @track costHasMismatch = false;
    @track invHasMismatch = false;

    @track poAlertMessage = '';
    @track costAlertMessage = '';
    @track invAlertMessage = '';

    @track accuracyPercentage = 0;

    @track isPOMissing = false;
    poDocumentId = null; 

    documentId;
    extractedJsonPayload;

    get pendingKey() {
        return `pendingInvoiceDoc_${this.recordId}`;
    }

    get pendingPOKey() {
        return `pendingPODoc_${this.recordId}`;
    }

    connectedCallback() {
        const leftoverDocId = sessionStorage.getItem(this.pendingKey);
        if (leftoverDocId) {
            sessionStorage.removeItem(this.pendingKey);
            deleteDocument({ contentDocumentId: leftoverDocId }).catch(e => console.error('Cleanup failed', e));
        }

        // A PO copy uploaded earlier that was never kept or discarded (e.g. page refreshed)
        const leftoverPODocId = sessionStorage.getItem(this.pendingPOKey);
        if (leftoverPODocId) {
            sessionStorage.removeItem(this.pendingPOKey);
            deleteDocument({ contentDocumentId: leftoverPODocId }).catch(e => console.error('PO cleanup failed', e));
        }
    }

    handleUploadFinished(event) {
        const uploadedFiles = event.detail.files;
        if (uploadedFiles && uploadedFiles.length > 0) {
            this.documentId = uploadedFiles[0].documentId;
            sessionStorage.setItem(this.pendingKey, this.documentId);
            this.startExtraction();
        }
    }

    startExtraction() {
        this.isLoading = true;
        this.showResults = false;

        processUploadedInvoice({
            recordId: this.recordId,
            contentDocumentId: this.documentId
        })
        .then(result => {
            this.isLoading = false;

            if (!result || result.hasError) {
                this.deleteFileAutomatically();
                return;
            }

            this.extractedJsonPayload = result.rawJson;
            this.accuracyPercentage = result.accuracyPercentage !== undefined ? result.accuracyPercentage : 0;

            try {
                const parsedData = JSON.parse(result.rawJson);
                if (!parsedData.purchase_orders) {
                    this.isPOMissing = true; 
                } else {
                    this.isPOMissing = false;
                }
            } catch (e) {
                console.error('Error parsing raw JSON', e);
            }

            this.poHasMismatch = !!result.poHasMismatch;
            this.costHasMismatch = !!result.costHasMismatch;
            this.invHasMismatch = !!result.invHasMismatch;

            this.poFields = this.formatFields(result.poFields || []);
            this.costFields = this.formatFields(result.costFields || []);
            this.invFields = this.formatFields(result.invFields || []);

            this.poAlertMessage = this.generateMismatchAlert(this.poFields);
            this.costAlertMessage = this.generateMismatchAlert(this.costFields);
            this.invAlertMessage = this.generateMismatchAlert(this.invFields);

            this.showResults = true;
        })
        .catch(error => {
            this.isLoading = false;
            this.deleteFileAutomatically();
        });
    }

    handlePOUploadFinished(event) {
        const uploadedFiles = event.detail.files;
        if (uploadedFiles && uploadedFiles.length > 0) {
            this.poDocumentId = uploadedFiles[0].documentId;
            sessionStorage.setItem(this.pendingPOKey, this.poDocumentId);
            this.isLoading = true;
            this.showResults = false;

            linkDocumentToSSARequest({
                paymentRequestId: this.recordId,
                contentDocumentId: this.poDocumentId
            })
            .then(() => {
                this.dispatchEvent(new ShowToastEvent({ 
                    title: 'Re-validating...', 
                    message: 'Checking uploaded PO copy.', 
                    variant: 'info',
                    mode: 'dismissable' 
                }));
                
                // UPDATED: Added a 1.5-second buffer to allow Salesforce 
                // to index the newly linked document before Einstein tries to read it.
                setTimeout(() => {
                    this.startExtraction(); 
                }, 1500);
            })
            .catch(error => {
                this.isLoading = false;
                this.showResults = true;
            });
        }
    }

    handleDiscardPO() {
        if (!this.poDocumentId) return;
        
        this.isLoading = true;

        deleteDocument({ contentDocumentId: this.poDocumentId })
            .then(() => {
                sessionStorage.removeItem(this.pendingPOKey);
                this.poDocumentId = null;
                this.isPOMissing = true;
                
                // UPDATED: Instead of calling this.startExtraction() and making the AI run again,
                // we instantly wipe the PO details from the UI.
                this.poHasMismatch = true;
                this.poFields = this.formatFields([{
                    fieldName: 'PO Data', 
                    sfValue: 'Expected PO Details', 
                    docValue: 'No PO found in document', 
                    isMatched: false
                }]);
                this.poAlertMessage = '';

                this.isLoading = false;
            })
            .catch(error => {
                this.isLoading = false;
                console.error('Error deleting PO', error);
            });
    }

    // --- BUTTON DISABLING LOGIC ---
    get isKeepDisabled() {
        if (this.isPOMissing) {
            return true;
        }

        const criticalFields = ['rating', 'kva rating', 'esn number'];
        const hasCriticalMismatch = (fieldsList) => {
            if (!Array.isArray(fieldsList)) return false;
            return fieldsList.some(item => {
                const key = (item.fieldName || '').toLowerCase();
                return criticalFields.includes(key) && !item.isMatched;
            });
        };

        return (
            hasCriticalMismatch(this.poFields) ||
            hasCriticalMismatch(this.costFields) ||
            hasCriticalMismatch(this.invFields)
        );
    }

    // --- BUTTON HOVER TOOLTIP LOGIC ---
    get keepButtonTooltip() {
        if (this.isPOMissing) {
            return 'Firstly upload the PO copy.';
        }

        if (!this.isKeepDisabled) {
            return 'Click to accept and save document data.';
        }

        const criticalFields = ['rating', 'kva rating', 'esn number'];
        let failedList = [];

        const checkFields = (fieldsList, sectionName) => {
            if (!Array.isArray(fieldsList)) return;
            fieldsList.forEach(item => {
                const key = (item.fieldName || '').toLowerCase();
                if (criticalFields.includes(key) && !item.isMatched) {
                    failedList.push(`${sectionName}: ${item.fieldName}`);
                }
            });
        };

        checkFields(this.poFields, 'PO');
        checkFields(this.costFields, 'Cost Sheet');
        checkFields(this.invFields, 'Invoice');

        if (failedList.length > 0) {
            return `Cannot save document because key field(s) do not match: ${failedList.join(', ')}.`;
        }
        return 'Cannot save document due to mismatch in Rating or ESN Number.';
    }

    get accuracyStyle() {
        const percentage = this.accuracyPercentage;
        let color = percentage >= 90 ? '#1b8a47' : (percentage >= 50 ? '#c97a1a' : '#b3241c');
        return `background: conic-gradient(${color} ${percentage * 3.6}deg, #e3e6ec 0deg);`;
    }

    formatFields(fieldsList) {
        if (!Array.isArray(fieldsList)) return [];
        const redFields = ['invoice number', 'customer name', 'esn number', 'kva rating', 'rating'];

        return fieldsList.map(item => {
            const fieldKey = (item.fieldName || '').toLowerCase();
            const isRedCategory = redFields.includes(fieldKey);
            let valueClass = 'slds-text-color_default', iconName = 'utility:success', iconVariant = 'success', iconClass = 'slds-icon-text-success', statusText = 'Matched';

            if (item.isMatched) {
                // Keep default match styling
            } else if (isRedCategory) {
                valueClass = 'slds-text-color_error slds-text-title_bold';
                iconName = 'utility:error'; iconVariant = 'error'; iconClass = 'slds-icon-text-error'; statusText = 'Mismatch';
            } else {
                valueClass = 'slds-text-color_warning slds-text-title_bold';
                iconName = 'utility:warning'; iconVariant = 'warning'; iconClass = 'slds-icon-text-warning'; statusText = 'Mismatch';
            }

            return { ...item, iconName, iconVariant, iconClass, statusText, valueClass, rowClass: valueClass };
        });
    }

    generateMismatchAlert(fieldsList) {
        if (!Array.isArray(fieldsList) || fieldsList.length === 0) return '';
        const mismatchedFields = fieldsList.filter(f => !f.isMatched || f.isSoftMismatch).map(f => f.fieldName);
        return mismatchedFields.length > 0 ? `Mismatch found in: ${mismatchedFields.join(', ')}. The document values do not match the expected Salesforce records.` : '';
    }

    handleKeep() {
        if (!this.extractedJsonPayload || this.isKeepDisabled) return;

        this.isLoading = true;
        saveInvoiceJson({
            recordId: this.recordId,
            contentDocumentId: this.documentId,
            jsonPayload: this.extractedJsonPayload
        })
        .then(() => {
            this.isLoading = false;
            sessionStorage.removeItem(this.pendingKey);
            sessionStorage.removeItem(this.pendingPOKey);
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
            this.resetUI();
        })
        .catch(error => {
            this.isLoading = false;
        });
    }

    // Discards the invoice AND any PO copy uploaded in this session.
    handleDelete() {
        this.isLoading = true;
        deleteDocument({ contentDocumentId: this.documentId })
            .then(() => {
                if (this.poDocumentId) {
                    deleteDocument({ contentDocumentId: this.poDocumentId }).catch(e => console.error(e));
                }
                this.isLoading = false;
                sessionStorage.removeItem(this.pendingKey);
                sessionStorage.removeItem(this.pendingPOKey);
                this.resetUI();
            })
            .catch(error => {
                this.isLoading = false;
            });
    }

    // NEW: Discards ONLY the invoice. The PO copy uploaded in this session stays linked
    // to the SSA Request, and the user goes back to the upload screen to upload the
    // corrected invoice.
    handleDiscardInvoiceKeepPO() {
        this.isLoading = true;
        deleteDocument({ contentDocumentId: this.documentId })
            .then(() => {
                this.isLoading = false;
                sessionStorage.removeItem(this.pendingKey);

                // The PO copy is kept on purpose, so stop tracking it as pending:
                // a page refresh must not delete it, and resetUI() clears poDocumentId
                // so "Discard Documents" can no longer delete it either.
                sessionStorage.removeItem(this.pendingPOKey);
                this.resetUI();

                this.dispatchEvent(new ShowToastEvent({
                    title: 'Invoice discarded',
                    message: 'The PO copy has been kept. Please upload the correct invoice.',
                    variant: 'info'
                }));
            })
            .catch(error => {
                this.isLoading = false;
                console.error('Error discarding invoice', error);
            });
    }

    deleteFileAutomatically() {
        if (this.documentId) {
            sessionStorage.removeItem(this.pendingKey);
            deleteDocument({ contentDocumentId: this.documentId }).catch(e => console.error(e));
        }
    }

    resetUI() {
        this.showResults = false;
        this.documentId = null;
        this.poDocumentId = null;
        this.isPOMissing = false;
        this.extractedJsonPayload = null;
        this.poFields = [];
        this.costFields = [];
        this.invFields = [];
        this.poAlertMessage = '';
        this.costAlertMessage = '';
        this.invAlertMessage = '';
    }
}