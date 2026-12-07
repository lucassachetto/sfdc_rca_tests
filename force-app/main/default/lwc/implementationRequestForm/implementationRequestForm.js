import { LightningElement, api, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { refreshApex } from '@salesforce/apex';
import { FlowNavigationFinishEvent, FlowNavigationNextEvent } from 'lightning/flowSupport';
import getFormData from '@salesforce/apex/ImplementationRequestController.getFormData';
import saveRequests from '@salesforce/apex/ImplementationRequestController.saveRequests';
import ensureRequest from '@salesforce/apex/ImplementationRequestController.ensureRequest';
import refreshCompleteness from '@salesforce/apex/ImplementationRequestController.refreshCompleteness';

export default class ImplementationRequestForm extends LightningElement {
    @api recordId;
    @api availableActions = [];

    draftValues = {};
    localRequestIds = {};
    preparingUpload = {};
    expandedByLineId = {};
    isSaving = false;
    wiredResult;

    @wire(getFormData, { quoteId: '$recordId' })
    wiredForm(result) {
        this.wiredResult = result;
        if (result.data) {
            this.seedDraftValues(result.data);
            const nextIds = { ...this.localRequestIds };
            (result.data.products || []).forEach((product) => {
                if (product.requestId) {
                    nextIds[product.quoteLineId] = product.requestId;
                }
            });
            this.localRequestIds = nextIds;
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
            const requestId = this.localRequestIds[product.quoteLineId] || product.requestId;
            const fields = (product.fields || [])
                .map((field) => this.decorateField(product.quoteLineId, field, values, requestId))
                .filter((field) => field.isVisible);

            const dataFields = fields.filter((field) => !field.isFile);
            const fileFields = fields.filter((field) => field.isFile);
            const isComplete = product.isComplete === true;
            const hasRequest = Boolean(requestId);
            const isExpanded = this.expandedByLineId[product.quoteLineId] === true;

            return {
                ...product,
                key: product.quoteLineId,
                requestId,
                hasRequest,
                isExpanded,
                chevronIcon: isExpanded ? 'utility:chevrondown' : 'utility:chevronright',
                sectionClass: isExpanded
                    ? 'product-section slds-m-bottom_small'
                    : 'product-section product-section_collapsed slds-m-bottom_small',
                title: product.productCode
                    ? `${product.productName} (${product.productCode})`
                    : product.productName,
                statusLabel: isComplete ? 'Complete' : hasRequest ? 'Incomplete' : 'Not started',
                statusClass: isComplete
                    ? 'slds-badge slds-theme_success'
                    : 'slds-badge slds-theme_warning',
                dataFields,
                fileFields,
                hasDataFields: dataFields.length > 0,
                hasFileFields: fileFields.length > 0,
                hasAnyFields: fields.length > 0,
                preparingUpload: this.preparingUpload[product.quoteLineId] === true,
                fileCountLabel:
                    product.fileCount > 0
                        ? `${product.fileCount} file(s) attached`
                        : 'No files attached yet'
            };
        });
    }

    handleToggleSection(event) {
        const quoteLineId = event.currentTarget.dataset.quoteLineId;
        if (!quoteLineId) {
            return;
        }
        this.expandedByLineId = {
            ...this.expandedByLineId,
            [quoteLineId]: !this.expandedByLineId[quoteLineId]
        };
    }

    get heading() {
        const count = this.payload?.count || 0;
        return count === 1
            ? '1 product requires implementation'
            : `${count} products require implementation`;
    }

    get showSave() {
        return (this.products || []).some((product) => product.hasDataFields);
    }

    get disableSave() {
        return this.isSaving || !this.showForm;
    }

    get isInFlow() {
        return Array.isArray(this.availableActions) && this.availableActions.length > 0;
    }

    get canNavigateNext() {
        return this.availableActions?.includes('NEXT') || this.availableActions?.includes('FINISH');
    }

    get saveLabel() {
        return this.isInFlow && this.canNavigateNext ? 'Save & Next' : 'Save';
    }

    navigateFlowAfterSave() {
        if (!this.canNavigateNext) {
            return;
        }
        if (this.availableActions.includes('NEXT')) {
            this.dispatchEvent(new FlowNavigationNextEvent());
            return;
        }
        if (this.availableActions.includes('FINISH')) {
            this.dispatchEvent(new FlowNavigationFinishEvent());
        }
    }

    seedDraftValues(payload) {
        const next = {};
        (payload.products || []).forEach((product) => {
            next[product.quoteLineId] = { ...(product.values || {}) };
        });
        this.draftValues = next;
    }

    decorateField(quoteLineId, field, values, requestId) {
        const dataType = (field.dataType || '').toUpperCase();
        const rawValue = values[field.apiName];
        const isVisible = this.evaluateCondition(field.visibleWhen, values);
        const isRequired = field.requiredWhen
            ? this.evaluateCondition(field.requiredWhen, values)
            : field.required === true;

        return {
            ...field,
            inputKey: `${quoteLineId}-${field.apiName}`,
            quoteLineId,
            requestId,
            isVisible,
            isRequired,
            isFile: field.isFile === true || dataType === 'FILE',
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
                dataType !== 'INTEGER' &&
                dataType !== 'FILE',
            value: rawValue == null ? '' : rawValue,
            checked: Boolean(rawValue),
            multiValue: Array.isArray(rawValue) ? rawValue : []
        };
    }

    evaluateCondition(condition, values) {
        if (!condition || !condition.field) {
            return true;
        }
        const raw = values ? values[condition.field] : null;
        const op = (condition.operator || 'notBlank').toLowerCase();
        if (op === 'notblank') {
            return !this.isBlank(raw);
        }
        if (op === 'blank') {
            return this.isBlank(raw);
        }
        if (op === 'equals') {
            return String(raw) === String(condition.value);
        }
        if (op === 'notequals') {
            return String(raw) !== String(condition.value);
        }
        return !this.isBlank(raw);
    }

    isBlank(value) {
        return (
            value === null ||
            value === undefined ||
            value === '' ||
            (Array.isArray(value) && value.length === 0)
        );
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

        const nextValues = {
            ...(this.draftValues[quoteLineId] || {}),
            [fieldName]: value
        };

        const product = (this.payload?.products || []).find((item) => item.quoteLineId === quoteLineId);
        (product?.fields || []).forEach((field) => {
            if (!field.visibleWhen) {
                return;
            }
            if (!this.evaluateCondition(field.visibleWhen, nextValues) && !field.isFile) {
                nextValues[field.apiName] = field.dataType === 'MULTIPICKLIST' ? [] : null;
            }
        });

        this.draftValues = {
            ...this.draftValues,
            [quoteLineId]: nextValues
        };
    }

    async handlePrepareUpload(event) {
        const quoteLineId = event.target.dataset.quoteLineId;
        const productId = event.target.dataset.productId;
        if (!quoteLineId) {
            return;
        }

        this.preparingUpload = { ...this.preparingUpload, [quoteLineId]: true };
        try {
            const requestId = await ensureRequest({
                quoteId: this.recordId,
                quoteLineId,
                productId
            });
            this.localRequestIds = {
                ...this.localRequestIds,
                [quoteLineId]: requestId
            };
            await refreshApex(this.wiredResult);
        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Could not prepare upload',
                    message: this.reduceErrors(error),
                    variant: 'error'
                })
            );
        } finally {
            this.preparingUpload = { ...this.preparingUpload, [quoteLineId]: false };
        }
    }

    async handleUploadFinished(event) {
        const quoteLineId = event.target.dataset.quoteLineId;
        const requestId = this.localRequestIds[quoteLineId] || event.target.dataset.requestId;
        const uploaded = event.detail?.files?.length || 0;

        try {
            if (requestId) {
                await refreshCompleteness({ requestId });
            }
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Upload complete',
                    message: `${uploaded} file(s) uploaded.`,
                    variant: 'success'
                })
            );
            await refreshApex(this.wiredResult);
        } catch (error) {
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Upload saved, completeness refresh failed',
                    message: this.reduceErrors(error),
                    variant: 'warning'
                })
            );
        }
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

        const requests = (this.payload?.products || [])
            .map((product) => {
                const values = { ...(this.draftValues[product.quoteLineId] || {}) };
                (product.fields || []).forEach((field) => {
                    if (field.isFile) {
                        return;
                    }
                    if (!this.evaluateCondition(field.visibleWhen, values)) {
                        values[field.apiName] = null;
                    }
                });
                const hasDataFields = (product.fields || []).some(
                    (field) => !field.isFile && this.evaluateCondition(field.visibleWhen, values)
                );
                if (!hasDataFields && !Object.keys(values).length) {
                    return null;
                }
                return {
                    quoteLineId: product.quoteLineId,
                    productId: product.productId,
                    requestId: this.localRequestIds[product.quoteLineId] || product.requestId,
                    values
                };
            })
            .filter(Boolean);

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
            if (this.isInFlow && this.canNavigateNext) {
                this.navigateFlowAfterSave();
            } else {
                await refreshApex(this.wiredResult);
            }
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
            const requestId = this.localRequestIds[product.quoteLineId] || product.requestId;
            (product.fields || []).forEach((field) => {
                if (!this.evaluateCondition(field.visibleWhen, values)) {
                    return;
                }
                const required = field.requiredWhen
                    ? this.evaluateCondition(field.requiredWhen, values)
                    : field.required === true;
                if (!required) {
                    return;
                }
                if (field.isFile) {
                    if (!(product.hasFile || product.fileCount > 0) || !requestId) {
                        missing.push(`${product.productName}: ${field.label || 'Attachment'}`);
                    }
                    return;
                }
                if (this.isBlank(values[field.apiName])) {
                    missing.push(`${product.productName}: ${field.label || field.apiName}`);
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
