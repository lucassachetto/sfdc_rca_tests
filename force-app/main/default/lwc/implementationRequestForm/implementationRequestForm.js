import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import getFormData from '@salesforce/apex/ImplementationRequestController.getFormData';
import saveRequests from '@salesforce/apex/ImplementationRequestController.saveRequests';

export default class ImplementationRequestForm extends LightningElement {
    @api recordId;

    draftValues = {};
    isSaving = false;
    wiredResult;

    @wire(getFormData, { quoteId: '$recordId' })
    wiredForm(result) {
        this.wiredResult = result;
        if (result.data) {
            this.seedDraftValues(result.data);
        }
    }

    get isLoading() {
        return !this.wiredResult || (this.wiredResult.data === undefined && !this.wiredResult.error);
    }

    get hasError() {
        return Boolean(this.wiredResult?.error);
    }

    get errorMessage() {
        return this.reduceErrors(this.wiredResult?.error);
    }

    get payload() {
        return this.wiredResult?.data;
    }

    get showForm() {
        return Boolean(this.payload?.hasImplementationProducts);
    }

    get products() {
        if (!this.payload?.products) {
            return [];
        }
        return this.payload.products.map((product) => {
            const values = this.draftValues[product.quoteLineId] || {};
            return {
                ...product,
                key: product.quoteLineId,
                title: product.productCode
                    ? `${product.productName} (${product.productCode})`
                    : product.productName,
                statusLabel: product.requestId ? 'Existing request' : 'New request',
                statusClass: product.requestId
                    ? 'slds-badge slds-theme_success'
                    : 'slds-badge slds-theme_warning',
                requiredFields: (product.requiredFields || []).map((field) =>
                    this.decorateField(product.quoteLineId, field, values)
                ),
                optionalFields: (product.optionalFields || []).map((field) =>
                    this.decorateField(product.quoteLineId, field, values)
                ),
                hasAnyFields:
                    (product.requiredFields || []).length > 0 ||
                    (product.optionalFields || []).length > 0
            };
        });
    }

    get heading() {
        const count = this.payload?.count || 0;
        return count === 1
            ? '1 product requires implementation'
            : `${count} products require implementation`;
    }

    get disableSave() {
        return this.isSaving || !this.showForm;
    }

    seedDraftValues(payload) {
        const next = {};
        (payload.products || []).forEach((product) => {
            next[product.quoteLineId] = { ...(product.values || {}) };
        });
        this.draftValues = next;
    }

    decorateField(quoteLineId, field, values) {
        const dataType = (field.dataType || '').toUpperCase();
        const rawValue = values[field.apiName];
        return {
            ...field,
            inputKey: `${quoteLineId}-${field.apiName}`,
            quoteLineId,
            isDate: dataType === 'DATE',
            isDateTime: dataType === 'DATETIME',
            isCheckbox: dataType === 'BOOLEAN',
            isPicklist: dataType === 'PICKLIST',
            isMultiPicklist: dataType === 'MULTIPICKLIST',
            isNumber:
                dataType === 'DOUBLE' ||
                dataType === 'CURRENCY' ||
                dataType === 'PERCENT' ||
                dataType === 'INTEGER',
            isText:
                dataType !== 'DATE' &&
                dataType !== 'DATETIME' &&
                dataType !== 'BOOLEAN' &&
                dataType !== 'PICKLIST' &&
                dataType !== 'MULTIPICKLIST' &&
                dataType !== 'DOUBLE' &&
                dataType !== 'CURRENCY' &&
                dataType !== 'PERCENT' &&
                dataType !== 'INTEGER',
            value: rawValue == null ? '' : rawValue,
            checked: Boolean(rawValue),
            multiValue: Array.isArray(rawValue) ? rawValue : []
        };
    }

    handleFieldChange(event) {
        const { quoteLineId, fieldName, dataType } = event.target.dataset;
        if (!quoteLineId || !fieldName) {
            return;
        }

        let value;
        const type = (dataType || '').toUpperCase();
        if (type === 'BOOLEAN') {
            value = event.target.checked;
        } else if (type === 'MULTIPICKLIST') {
            value = event.detail.value;
        } else {
            value = event.detail?.value !== undefined ? event.detail.value : event.target.value;
        }

        this.draftValues = {
            ...this.draftValues,
            [quoteLineId]: {
                ...(this.draftValues[quoteLineId] || {}),
                [fieldName]: value
            }
        };
    }

    async handleSave() {
        const missing = this.validateRequired();
        if (missing.length) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Missing required fields',
                    message: missing.join(' | '),
                    variant: 'error'
                })
            );
            return;
        }

        const requests = (this.payload?.products || []).map((product) => ({
            quoteLineId: product.quoteLineId,
            productId: product.productId,
            requestId: product.requestId,
            values: this.draftValues[product.quoteLineId] || {}
        }));

        this.isSaving = true;
        try {
            await saveRequests({
                quoteId: this.recordId,
                requestsJson: JSON.stringify(requests)
            });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Saved',
                    message: 'Implementation requests were saved.',
                    variant: 'success'
                })
            );
            await refreshApex(this.wiredResult);
        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Save failed',
                    message: this.reduceErrors(error),
                    variant: 'error'
                })
            );
        } finally {
            this.isSaving = false;
        }
    }

    validateRequired() {
        const missing = [];
        (this.payload?.products || []).forEach((product) => {
            const values = this.draftValues[product.quoteLineId] || {};
            (product.requiredFields || []).forEach((field) => {
                const value = values[field.apiName];
                const empty =
                    value === null ||
                    value === undefined ||
                    value === '' ||
                    (Array.isArray(value) && value.length === 0);
                if (empty) {
                    missing.push(`${product.productName}: ${field.label}`);
                }
            });
        });
        return missing;
    }

    reduceErrors(error) {
        if (!error) {
            return 'Unknown error';
        }
        if (Array.isArray(error.body)) {
            return error.body.map((e) => e.message).join(', ');
        }
        if (typeof error.body?.message === 'string') {
            return error.body.message;
        }
        if (typeof error.message === 'string') {
            return error.message;
        }
        return 'Unknown error';
    }
}
