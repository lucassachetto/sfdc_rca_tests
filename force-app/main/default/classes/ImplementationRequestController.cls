public with sharing class ImplementationRequestController {
    private static final String REQUEST_OBJECT = 'Implementation_Request__c';

    @AuraEnabled(cacheable=true)
    public static FormPayload getFormData(Id quoteId) {
        if (quoteId == null) {
            throw new AuraHandledException('Quote Id is required.');
        }

        FormPayload payload = new FormPayload();
        payload.quoteId = quoteId;
        payload.products = new List<ProductForm>();

        List<QuoteLineItem> lines = [
            SELECT Id, QuoteId, Product2Id, Product2.Name, Product2.ProductCode, Requires_Implementation__c
            FROM QuoteLineItem
            WHERE QuoteId = :quoteId AND Requires_Implementation__c = TRUE
            ORDER BY CreatedDate ASC
        ];

        payload.hasImplementationProducts = !lines.isEmpty();
        payload.count = lines.size();
        if (lines.isEmpty()) {
            return payload;
        }

        Map<String, Implementation_Product_Config__mdt> configByCode = new Map<String, Implementation_Product_Config__mdt>();
        Map<String, Implementation_Product_Config__mdt> configByName = new Map<String, Implementation_Product_Config__mdt>();
        Set<String> configuredFields = new Set<String>{
            'Id',
            'Quote__c',
            'QuoteLine__c',
            'Product2__c',
            'Go_Live_Date__c',
            'Priority__c',
            'Scope_Areas__c'
        };

        for (Implementation_Product_Config__mdt config : [
            SELECT DeveloperName, Product_Name__c, Product_Code__c, Required_Field_Set__c, Optional_Field_Set__c, Active__c
            FROM Implementation_Product_Config__mdt
            WHERE Active__c = TRUE
        ]) {
            if (String.isNotBlank(config.Product_Code__c)) {
                configByCode.put(config.Product_Code__c.trim().toLowerCase(), config);
            }
            if (String.isNotBlank(config.Product_Name__c)) {
                configByName.put(config.Product_Name__c.trim().toLowerCase(), config);
            }
            configuredFields.addAll(parseFieldNames(config.Required_Field_Set__c));
            configuredFields.addAll(parseFieldNames(config.Optional_Field_Set__c));
        }

        Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.Implementation_Request__c.fields.getMap();
        Set<String> selectableFields = new Set<String>();
        for (String apiName : configuredFields) {
            if (fieldMap.containsKey(apiName)) {
                selectableFields.add(apiName);
            }
        }

        Set<Id> lineIds = new Set<Id>();
        for (QuoteLineItem line : lines) {
            lineIds.add(line.Id);
        }

        Map<Id, Implementation_Request__c> requestByLineId = new Map<Id, Implementation_Request__c>();
        String soql =
            'SELECT ' +
            String.join(new List<String>(selectableFields), ', ') +
            ' FROM Implementation_Request__c WHERE Quote__c = :quoteId AND QuoteLine__c IN :lineIds';
        for (Implementation_Request__c request : Database.query(soql)) {
            if (request.QuoteLine__c != null) {
                requestByLineId.put(request.QuoteLine__c, request);
            }
        }

        for (QuoteLineItem line : lines) {
            ProductForm form = new ProductForm();
            form.quoteLineId = line.Id;
            form.productId = line.Product2Id;
            form.productName = line.Product2 != null ? line.Product2.Name : null;
            form.productCode = line.Product2 != null ? line.Product2.ProductCode : null;
            form.requiredFields = new List<FieldDef>();
            form.optionalFields = new List<FieldDef>();
            form.values = new Map<String, Object>();

            Implementation_Product_Config__mdt config = resolveConfig(line, configByCode, configByName);
            form.hasConfig = config != null;
            form.configDeveloperName = config != null ? config.DeveloperName : null;

            Implementation_Request__c existing = requestByLineId.get(line.Id);
            if (existing != null) {
                form.requestId = existing.Id;
            }

            if (config != null) {
                for (String apiName : parseFieldNames(config.Required_Field_Set__c)) {
                    FieldDef def = buildFieldDef(apiName, fieldMap, true);
                    if (def != null) {
                        form.requiredFields.add(def);
                        form.values.put(apiName, serializeValue(existing, apiName, fieldMap));
                    }
                }
                for (String apiName : parseFieldNames(config.Optional_Field_Set__c)) {
                    FieldDef def = buildFieldDef(apiName, fieldMap, false);
                    if (def != null) {
                        form.optionalFields.add(def);
                        form.values.put(apiName, serializeValue(existing, apiName, fieldMap));
                    }
                }
            }

            payload.products.add(form);
        }

        return payload;
    }

    @AuraEnabled
    public static void saveRequests(Id quoteId, String requestsJson) {
        if (quoteId == null) {
            throw new AuraHandledException('Quote Id is required.');
        }
        if (String.isBlank(requestsJson)) {
            throw new AuraHandledException('Nothing to save.');
        }

        List<Object> rawSaves;
        try {
            rawSaves = (List<Object>) JSON.deserializeUntyped(requestsJson);
        } catch (Exception e) {
            throw new AuraHandledException('Invalid save payload.');
        }

        if (rawSaves == null || rawSaves.isEmpty()) {
            return;
        }

        Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.Implementation_Request__c.fields.getMap();
        Set<Id> lineIds = new Set<Id>();
        List<Map<String, Object>> saves = new List<Map<String, Object>>();
        for (Object rawSave : rawSaves) {
            Map<String, Object> saveReq = (Map<String, Object>) rawSave;
            saves.add(saveReq);
            if (saveReq.get('quoteLineId') != null) {
                lineIds.add((Id) String.valueOf(saveReq.get('quoteLineId')));
            }
        }

        Map<Id, QuoteLineItem> lineById = new Map<Id, QuoteLineItem>([
            SELECT Id, QuoteId, Product2Id, Requires_Implementation__c
            FROM QuoteLineItem
            WHERE Id IN :lineIds AND QuoteId = :quoteId AND Requires_Implementation__c = TRUE
        ]);

        Map<Id, Implementation_Request__c> existingByLineId = new Map<Id, Implementation_Request__c>();
        for (Implementation_Request__c existing : [
            SELECT Id, QuoteLine__c
            FROM Implementation_Request__c
            WHERE Quote__c = :quoteId AND QuoteLine__c IN :lineIds
        ]) {
            existingByLineId.put(existing.QuoteLine__c, existing);
        }

        List<Implementation_Request__c> toUpsert = new List<Implementation_Request__c>();

        for (Map<String, Object> saveReq : saves) {
            Id quoteLineId = saveReq.get('quoteLineId') == null
                ? null
                : (Id) String.valueOf(saveReq.get('quoteLineId'));
            QuoteLineItem line = lineById.get(quoteLineId);
            if (line == null) {
                throw new AuraHandledException('Quote line is not eligible for implementation on this quote.');
            }

            Implementation_Request__c request = existingByLineId.containsKey(line.Id)
                ? existingByLineId.get(line.Id)
                : new Implementation_Request__c(Quote__c = quoteId, QuoteLine__c = line.Id);

            Id productId = saveReq.get('productId') == null
                ? null
                : (Id) String.valueOf(saveReq.get('productId'));
            request.Product2__c = line.Product2Id != null ? line.Product2Id : productId;

            Map<String, Object> values = saveReq.get('values') == null
                ? new Map<String, Object>()
                : (Map<String, Object>) saveReq.get('values');
            for (String apiName : values.keySet()) {
                if (!fieldMap.containsKey(apiName)) {
                    continue;
                }
                Schema.DescribeFieldResult describe = fieldMap.get(apiName).getDescribe();
                if (!describe.isUpdateable() && request.Id != null) {
                    continue;
                }
                if (!describe.isCreateable() && request.Id == null) {
                    continue;
                }
                if (apiName == 'Id' || apiName == 'Quote__c' || apiName == 'QuoteLine__c') {
                    continue;
                }
                request.put(apiName, coerceValue(values.get(apiName), describe));
            }

            toUpsert.add(request);
        }

        if (!toUpsert.isEmpty()) {
            upsert toUpsert;
        }
    }

    private static Implementation_Product_Config__mdt resolveConfig(
        QuoteLineItem line,
        Map<String, Implementation_Product_Config__mdt> configByCode,
        Map<String, Implementation_Product_Config__mdt> configByName
    ) {
        String code = line.Product2 != null ? line.Product2.ProductCode : null;
        String name = line.Product2 != null ? line.Product2.Name : null;

        if (String.isNotBlank(code) && configByCode.containsKey(code.trim().toLowerCase())) {
            return configByCode.get(code.trim().toLowerCase());
        }
        if (String.isNotBlank(name) && configByName.containsKey(name.trim().toLowerCase())) {
            return configByName.get(name.trim().toLowerCase());
        }
        return null;
    }

    private static List<String> parseFieldNames(String jsonList) {
        List<String> names = new List<String>();
        if (String.isBlank(jsonList)) {
            return names;
        }
        try {
            List<Object> raw = (List<Object>) JSON.deserializeUntyped(jsonList.trim());
            for (Object item : raw) {
                if (item == null) {
                    continue;
                }
                String apiName = String.valueOf(item).trim();
                if (String.isNotBlank(apiName)) {
                    names.add(apiName);
                }
            }
        } catch (Exception e) {
            // Invalid JSON is treated as no fields configured.
        }
        return names;
    }

    private static FieldDef buildFieldDef(
        String apiName,
        Map<String, Schema.SObjectField> fieldMap,
        Boolean required
    ) {
        if (!fieldMap.containsKey(apiName)) {
            return null;
        }
        Schema.DescribeFieldResult describe = fieldMap.get(apiName).getDescribe();
        if (!describe.isAccessible()) {
            return null;
        }

        FieldDef def = new FieldDef();
        def.apiName = apiName;
        def.label = describe.getLabel();
        def.required = required;
        def.dataType = String.valueOf(describe.getType());
        def.options = new List<PicklistOption>();

        if (
            describe.getType() == Schema.DisplayType.Picklist ||
            describe.getType() == Schema.DisplayType.MultiPicklist
        ) {
            for (Schema.PicklistEntry entry : describe.getPicklistValues()) {
                if (!entry.isActive()) {
                    continue;
                }
                PicklistOption option = new PicklistOption();
                option.label = entry.getLabel();
                option.value = entry.getValue();
                def.options.add(option);
            }
        }
        return def;
    }

    private static Object serializeValue(
        Implementation_Request__c request,
        String apiName,
        Map<String, Schema.SObjectField> fieldMap
    ) {
        if (request == null || !fieldMap.containsKey(apiName)) {
            return null;
        }
        Object raw = request.get(apiName);
        if (raw == null) {
            return null;
        }

        Schema.DisplayType fieldType = fieldMap.get(apiName).getDescribe().getType();
        if (fieldType == Schema.DisplayType.Date && raw instanceof Date) {
            return String.valueOf((Date) raw);
        }
        if (fieldType == Schema.DisplayType.DateTime && raw instanceof Datetime) {
            return ((Datetime) raw).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss.SSS\'Z\'');
        }
        if (fieldType == Schema.DisplayType.MultiPicklist && raw instanceof String) {
            String multi = (String) raw;
            return String.isBlank(multi) ? new List<String>() : multi.split(';');
        }
        return raw;
    }

    private static Object coerceValue(Object raw, Schema.DescribeFieldResult describe) {
        if (raw == null || (raw instanceof String && String.isBlank((String) raw))) {
            return null;
        }

        Schema.DisplayType fieldType = describe.getType();
        if (fieldType == Schema.DisplayType.Date) {
            if (raw instanceof Date) {
                return raw;
            }
            return Date.valueOf(String.valueOf(raw).left(10));
        }
        if (fieldType == Schema.DisplayType.DateTime) {
            if (raw instanceof Datetime) {
                return raw;
            }
            return Datetime.valueOfGmt(String.valueOf(raw).replace('T', ' ').replace('Z', ''));
        }
        if (fieldType == Schema.DisplayType.Boolean) {
            if (raw instanceof Boolean) {
                return raw;
            }
            return Boolean.valueOf(String.valueOf(raw));
        }
        if (fieldType == Schema.DisplayType.Integer) {
            return Integer.valueOf(String.valueOf(raw));
        }
        if (fieldType == Schema.DisplayType.Double || fieldType == Schema.DisplayType.Currency || fieldType == Schema.DisplayType.Percent) {
            return Decimal.valueOf(String.valueOf(raw));
        }
        if (fieldType == Schema.DisplayType.MultiPicklist) {
            if (raw instanceof List<Object>) {
                List<String> parts = new List<String>();
                for (Object item : (List<Object>) raw) {
                    if (item != null && String.isNotBlank(String.valueOf(item))) {
                        parts.add(String.valueOf(item));
                    }
                }
                return String.join(parts, ';');
            }
            return String.valueOf(raw);
        }
        return raw;
    }

    public class FormPayload {
        @AuraEnabled public Id quoteId;
        @AuraEnabled public Boolean hasImplementationProducts;
        @AuraEnabled public Integer count;
        @AuraEnabled public List<ProductForm> products;
    }

    public class ProductForm {
        @AuraEnabled public Id quoteLineId;
        @AuraEnabled public Id productId;
        @AuraEnabled public Id requestId;
        @AuraEnabled public String productName;
        @AuraEnabled public String productCode;
        @AuraEnabled public Boolean hasConfig;
        @AuraEnabled public String configDeveloperName;
        @AuraEnabled public List<FieldDef> requiredFields;
        @AuraEnabled public List<FieldDef> optionalFields;
        @AuraEnabled public Map<String, Object> values;
    }

    public class FieldDef {
        @AuraEnabled public String apiName;
        @AuraEnabled public String label;
        @AuraEnabled public String dataType;
        @AuraEnabled public Boolean required;
        @AuraEnabled public List<PicklistOption> options;
    }

    public class PicklistOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
    }

}
