public with sharing class ImplementationRequestController {
    private static final String FILE_TYPE = 'file';
    private static final Set<String> SYSTEM_FIELDS = new Set<String>{
        'Id',
        'Quote__c',
        'QuoteLine__c',
        'Product2__c',
        'Is_Complete__c'
    };

    @AuraEnabled(cacheable=true)
    public static FormPayload getFormData(Id quoteId) {
        if (quoteId == null) {
            throw auraError('Quote Id is required.');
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

        ConfigIndex configs = loadConfigIndex();
        Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.Implementation_Request__c.fields.getMap();
        Set<String> selectableFields = collectQueryableFields(configs, fieldMap);

        Set<Id> lineIds = new Set<Id>();
        for (QuoteLineItem line : lines) {
            lineIds.add(line.Id);
        }

        Map<Id, Implementation_Request__c> requestByLineId = queryRequestsByQuoteLines(
            quoteId,
            lineIds,
            selectableFields
        );
        Map<Id, Integer> fileCountByRequestId = countFiles(requestByLineId.values());

        for (QuoteLineItem line : lines) {
            ProductForm form = new ProductForm();
            form.quoteLineId = line.Id;
            form.productId = line.Product2Id;
            form.productName = line.Product2 != null ? line.Product2.Name : null;
            form.productCode = line.Product2 != null ? line.Product2.ProductCode : null;
            form.fields = new List<FieldDef>();
            form.values = new Map<String, Object>();
            form.hasFile = false;
            form.fileCount = 0;
            form.isComplete = false;

            Implementation_Product_Config__mdt config = resolveConfig(line, configs);
            form.hasConfig = config != null;
            form.configDeveloperName = config != null ? config.DeveloperName : null;

            Implementation_Request__c existing = requestByLineId.get(line.Id);
            if (existing != null) {
                form.requestId = existing.Id;
                form.isComplete = existing.Is_Complete__c == true;
                form.fileCount = fileCountByRequestId.containsKey(existing.Id)
                    ? fileCountByRequestId.get(existing.Id)
                    : 0;
                form.hasFile = form.fileCount > 0;
            }

            if (config != null) {
                for (FieldRule rule : parseRules(config)) {
                    FieldDef def = buildFieldDef(rule, fieldMap);
                    if (def == null) {
                        continue;
                    }
                    form.fields.add(def);
                    if (!def.isFile) {
                        form.values.put(rule.apiName, serializeValue(existing, rule.apiName, fieldMap));
                    }
                }
            }

            payload.products.add(form);
        }

        return payload;
    }

    @AuraEnabled
    public static Id ensureRequest(Id quoteId, Id quoteLineId, Id productId) {
        if (quoteId == null || quoteLineId == null) {
            throw auraError('Quote Id and Quote Line Id are required.');
        }

        List<QuoteLineItem> lines = [
            SELECT Id, QuoteId, Product2Id, Requires_Implementation__c
            FROM QuoteLineItem
            WHERE Id = :quoteLineId AND QuoteId = :quoteId AND Requires_Implementation__c = TRUE
            LIMIT 1
        ];
        if (lines.isEmpty()) {
            throw auraError('Quote line is not eligible for implementation on this quote.');
        }
        QuoteLineItem line = lines[0];

        List<Implementation_Request__c> existing = [
            SELECT Id
            FROM Implementation_Request__c
            WHERE Quote__c = :quoteId AND QuoteLine__c = :quoteLineId
            LIMIT 1
        ];
        if (!existing.isEmpty()) {
            return existing[0].Id;
        }

        Implementation_Request__c request = new Implementation_Request__c(
            Quote__c = quoteId,
            QuoteLine__c = quoteLineId,
            Product2__c = line.Product2Id != null ? line.Product2Id : productId,
            Is_Complete__c = false
        );
        insert request;

        recalculateCompleteness(new List<Implementation_Request__c>{ request });
        return request.Id;
    }

    @AuraEnabled
    public static Boolean refreshCompleteness(Id requestId) {
        if (requestId == null) {
            throw auraError('Request Id is required.');
        }
        ConfigIndex configs = loadConfigIndex();
        Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.Implementation_Request__c.fields.getMap();
        Map<Id, Implementation_Request__c> requestsById = queryRequestsByIds(
            new Set<Id>{ requestId },
            collectQueryableFields(configs, fieldMap)
        );
        if (requestsById.isEmpty()) {
            throw auraError('Implementation request was not found.');
        }
        recalculateCompleteness(new List<Implementation_Request__c>{ requestsById.get(requestId) });
        Implementation_Request__c updated = [
            SELECT Is_Complete__c
            FROM Implementation_Request__c
            WHERE Id = :requestId
            LIMIT 1
        ];
        return updated.Is_Complete__c;
    }

    @AuraEnabled
    public static void saveRequests(Id quoteId, String requestsJson) {
        if (quoteId == null) {
            throw auraError('Quote Id is required.');
        }
        if (String.isBlank(requestsJson)) {
            throw auraError('Nothing to save.');
        }

        List<Object> rawSaves;
        try {
            rawSaves = (List<Object>) JSON.deserializeUntyped(requestsJson);
        } catch (Exception e) {
            throw auraError('Invalid save payload.');
        }
        if (rawSaves == null || rawSaves.isEmpty()) {
            return;
        }

        Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.Implementation_Request__c.fields.getMap();
        ConfigIndex configs = loadConfigIndex();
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
            SELECT Id, QuoteId, Product2Id, Product2.Name, Product2.ProductCode, Requires_Implementation__c
            FROM QuoteLineItem
            WHERE Id IN :lineIds AND QuoteId = :quoteId AND Requires_Implementation__c = TRUE
        ]);

        Map<Id, Implementation_Request__c> existingByLineId = queryRequestsByQuoteLines(
            quoteId,
            lineIds,
            collectQueryableFields(configs, fieldMap)
        );

        List<Implementation_Request__c> toUpsert = new List<Implementation_Request__c>();

        for (Map<String, Object> saveReq : saves) {
            Id quoteLineId = saveReq.get('quoteLineId') == null
                ? null
                : (Id) String.valueOf(saveReq.get('quoteLineId'));
            QuoteLineItem line = lineById.get(quoteLineId);
            if (line == null) {
                throw auraError('Quote line is not eligible for implementation on this quote.');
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

            Implementation_Product_Config__mdt config = resolveConfig(line, configs);
            List<FieldRule> rules = config == null ? new List<FieldRule>() : parseRules(config);
            Map<String, Object> effectiveValues = buildValueMap(request, fieldMap, rules);
            effectiveValues.putAll(values);

            for (FieldRule rule : rules) {
                if (isFileRule(rule) || !fieldMap.containsKey(rule.apiName)) {
                    continue;
                }
                if (!isRuleVisible(rule, effectiveValues)) {
                    values.put(rule.apiName, null);
                }
            }

            for (String apiName : values.keySet()) {
                if (!fieldMap.containsKey(apiName) || SYSTEM_FIELDS.contains(apiName)) {
                    continue;
                }
                Schema.DescribeFieldResult describe = fieldMap.get(apiName).getDescribe();
                if (!describe.isUpdateable() && request.Id != null) {
                    continue;
                }
                if (!describe.isCreateable() && request.Id == null) {
                    continue;
                }
                Object coerced = coerceValue(values.get(apiName), describe);
                request.put(apiName, coerced);
                effectiveValues.put(apiName, values.get(apiName));
            }

            Boolean hasFile = request.Id != null && countFiles(new List<Implementation_Request__c>{ request }).get(request.Id) > 0;
            request.Is_Complete__c = evaluateComplete(rules, effectiveValues, hasFile == true);
            toUpsert.add(request);
        }

        if (!toUpsert.isEmpty()) {
            upsert toUpsert;
            recalculateCompleteness(toUpsert);
        }
    }

    private static void recalculateCompleteness(List<Implementation_Request__c> requests) {
        if (requests == null || requests.isEmpty()) {
            return;
        }

        Set<Id> requestIds = new Set<Id>();
        Set<Id> productIds = new Set<Id>();
        for (Implementation_Request__c request : requests) {
            if (request.Id != null) {
                requestIds.add(request.Id);
            }
            if (request.Product2__c != null) {
                productIds.add(request.Product2__c);
            }
        }

        ConfigIndex configs = loadConfigIndex();
        Map<String, Schema.SObjectField> fieldMap = Schema.SObjectType.Implementation_Request__c.fields.getMap();
        Map<Id, Implementation_Request__c> freshById = queryRequestsByIds(
            requestIds,
            collectQueryableFields(configs, fieldMap)
        );

        Map<Id, Product2> productsById = new Map<Id, Product2>([
            SELECT Id, Name, ProductCode
            FROM Product2
            WHERE Id IN :productIds
        ]);

        Map<Id, Integer> fileCounts = countFiles(freshById.values());
        List<Implementation_Request__c> updates = new List<Implementation_Request__c>();

        for (Implementation_Request__c request : freshById.values()) {
            Product2 product = request.Product2__r != null
                ? request.Product2__r
                : productsById.get(request.Product2__c);
            Implementation_Product_Config__mdt config = resolveConfig(product, configs);
            List<FieldRule> rules = config == null ? new List<FieldRule>() : parseRules(config);
            Map<String, Object> values = buildValueMap(request, fieldMap, rules);
            Boolean hasFile = fileCounts.containsKey(request.Id) && fileCounts.get(request.Id) > 0;
            Boolean complete = evaluateComplete(rules, values, hasFile);
            if (request.Is_Complete__c != complete) {
                updates.add(new Implementation_Request__c(Id = request.Id, Is_Complete__c = complete));
            }
        }

        if (!updates.isEmpty()) {
            update updates;
        }
    }

    private static Boolean evaluateComplete(
        List<FieldRule> rules,
        Map<String, Object> values,
        Boolean hasFile
    ) {
        for (FieldRule rule : rules) {
            if (!isRuleVisible(rule, values)) {
                continue;
            }
            if (!isRuleRequired(rule, values)) {
                continue;
            }
            if (isFileRule(rule)) {
                if (hasFile != true) {
                    return false;
                }
                continue;
            }
            if (isBlankValue(values.get(rule.apiName))) {
                return false;
            }
        }
        return true;
    }

    private static Map<String, Object> buildValueMap(
        Implementation_Request__c request,
        Map<String, Schema.SObjectField> fieldMap,
        List<FieldRule> rules
    ) {
        Map<String, Object> values = new Map<String, Object>();
        if (request == null || rules == null) {
            return values;
        }
        for (FieldRule rule : rules) {
            if (isFileRule(rule) || !fieldMap.containsKey(rule.apiName)) {
                continue;
            }
            values.put(rule.apiName, serializeValue(request, rule.apiName, fieldMap));
        }
        return values;
    }

    private static Set<String> collectQueryableFields(
        ConfigIndex configs,
        Map<String, Schema.SObjectField> fieldMap
    ) {
        Set<String> selectableFields = new Set<String>(SYSTEM_FIELDS);
        if (configs == null || configs.all == null) {
            return selectableFields;
        }
        for (Implementation_Product_Config__mdt config : configs.all) {
            for (FieldRule rule : parseRules(config)) {
                addQueryableField(selectableFields, fieldMap, rule.apiName, rule);
                if (rule.visibleWhen != null) {
                    addQueryableField(selectableFields, fieldMap, rule.visibleWhen.field, null);
                }
                if (rule.requiredWhen != null) {
                    addQueryableField(selectableFields, fieldMap, rule.requiredWhen.field, null);
                }
            }
        }
        return selectableFields;
    }

    private static void addQueryableField(
        Set<String> selectableFields,
        Map<String, Schema.SObjectField> fieldMap,
        String apiName,
        FieldRule rule
    ) {
        if (String.isBlank(apiName) || (rule != null && isFileRule(rule))) {
            return;
        }
        if (!fieldMap.containsKey(apiName)) {
            return;
        }
        Schema.DescribeFieldResult describe = fieldMap.get(apiName).getDescribe();
        if (!describe.isAccessible()) {
            return;
        }
        selectableFields.add(apiName);
    }

    private static List<String> buildSelectClause(Set<String> selectableFields) {
        Set<String> fields = new Set<String>(selectableFields);
        fields.addAll(SYSTEM_FIELDS);
        // Always resolve product matching without hardcoding business fields.
        fields.add('Product2__r.Name');
        fields.add('Product2__r.ProductCode');
        return new List<String>(fields);
    }

    private static Map<Id, Implementation_Request__c> queryRequestsByQuoteLines(
        Id quoteId,
        Set<Id> lineIds,
        Set<String> selectableFields
    ) {
        Map<Id, Implementation_Request__c> requestByLineId = new Map<Id, Implementation_Request__c>();
        if (lineIds == null || lineIds.isEmpty()) {
            return requestByLineId;
        }
        String soql =
            'SELECT ' +
            String.join(buildSelectClause(selectableFields), ', ') +
            ' FROM Implementation_Request__c WHERE Quote__c = :quoteId AND QuoteLine__c IN :lineIds';
        for (Implementation_Request__c request : Database.query(soql)) {
            if (request.QuoteLine__c != null) {
                requestByLineId.put(request.QuoteLine__c, request);
            }
        }
        return requestByLineId;
    }

    private static Map<Id, Implementation_Request__c> queryRequestsByIds(
        Set<Id> requestIds,
        Set<String> selectableFields
    ) {
        Map<Id, Implementation_Request__c> requestsById = new Map<Id, Implementation_Request__c>();
        if (requestIds == null || requestIds.isEmpty()) {
            return requestsById;
        }
        String soql =
            'SELECT ' +
            String.join(buildSelectClause(selectableFields), ', ') +
            ' FROM Implementation_Request__c WHERE Id IN :requestIds';
        for (Implementation_Request__c request : Database.query(soql)) {
            requestsById.put(request.Id, request);
        }
        return requestsById;
    }

    private static Map<Id, Integer> countFiles(List<Implementation_Request__c> requests) {
        Map<Id, Integer> counts = new Map<Id, Integer>();
        Set<Id> requestIds = new Set<Id>();
        for (Implementation_Request__c request : requests) {
            if (request != null && request.Id != null) {
                requestIds.add(request.Id);
                counts.put(request.Id, 0);
            }
        }
        if (requestIds.isEmpty()) {
            return counts;
        }
        for (AggregateResult row : [
            SELECT LinkedEntityId entityId, COUNT(Id) fileCount
            FROM ContentDocumentLink
            WHERE LinkedEntityId IN :requestIds
            GROUP BY LinkedEntityId
        ]) {
            counts.put((Id) row.get('entityId'), (Integer) row.get('fileCount'));
        }
        return counts;
    }

    private static ConfigIndex loadConfigIndex() {
        ConfigIndex index = new ConfigIndex();
        index.all = [
            SELECT
                DeveloperName,
                Product_Name__c,
                Product_Code__c,
                Required_Field_Set__c,
                Optional_Field_Set__c,
                Field_Rules__c,
                Active__c
            FROM Implementation_Product_Config__mdt
            WHERE Active__c = TRUE
        ];
        index.byCode = new Map<String, Implementation_Product_Config__mdt>();
        index.byName = new Map<String, Implementation_Product_Config__mdt>();
        for (Implementation_Product_Config__mdt config : index.all) {
            if (String.isNotBlank(config.Product_Code__c)) {
                index.byCode.put(config.Product_Code__c.trim().toLowerCase(), config);
            }
            if (String.isNotBlank(config.Product_Name__c)) {
                index.byName.put(config.Product_Name__c.trim().toLowerCase(), config);
            }
        }
        return index;
    }

    private static Implementation_Product_Config__mdt resolveConfig(QuoteLineItem line, ConfigIndex configs) {
        String code = line.Product2 != null ? line.Product2.ProductCode : null;
        String name = line.Product2 != null ? line.Product2.Name : null;
        return resolveConfig(code, name, configs);
    }

    private static Implementation_Product_Config__mdt resolveConfig(Product2 product, ConfigIndex configs) {
        if (product == null) {
            return null;
        }
        return resolveConfig(product.ProductCode, product.Name, configs);
    }

    private static Implementation_Product_Config__mdt resolveConfig(
        String code,
        String name,
        ConfigIndex configs
    ) {
        if (String.isNotBlank(code) && configs.byCode.containsKey(code.trim().toLowerCase())) {
            return configs.byCode.get(code.trim().toLowerCase());
        }
        if (String.isNotBlank(name) && configs.byName.containsKey(name.trim().toLowerCase())) {
            return configs.byName.get(name.trim().toLowerCase());
        }
        return null;
    }

    private static List<FieldRule> parseRules(Implementation_Product_Config__mdt config) {
        List<FieldRule> rules = new List<FieldRule>();
        if (config == null) {
            return rules;
        }

        if (String.isNotBlank(config.Field_Rules__c)) {
            try {
                List<Object> rawRules = (List<Object>) JSON.deserializeUntyped(config.Field_Rules__c.trim());
                for (Object rawRule : rawRules) {
                    Map<String, Object> ruleMap = (Map<String, Object>) rawRule;
                    FieldRule rule = new FieldRule();
                    rule.apiName = ruleMap.get('apiName') == null ? null : String.valueOf(ruleMap.get('apiName')).trim();
                    rule.label = ruleMap.get('label') == null ? null : String.valueOf(ruleMap.get('label'));
                    rule.type = ruleMap.get('type') == null ? null : String.valueOf(ruleMap.get('type')).trim().toLowerCase();
                    rule.required = ruleMap.get('required') == true;
                    rule.visibleWhen = parseCondition(ruleMap.get('visibleWhen'));
                    rule.requiredWhen = parseCondition(ruleMap.get('requiredWhen'));
                    if (String.isNotBlank(rule.apiName)) {
                        rules.add(rule);
                    }
                }
                return rules;
            } catch (Exception e) {
                return rules;
            }
        }

        for (String apiName : parseFieldNames(config.Required_Field_Set__c)) {
            FieldRule rule = new FieldRule();
            rule.apiName = apiName;
            rule.required = true;
            rules.add(rule);
        }
        for (String apiName : parseFieldNames(config.Optional_Field_Set__c)) {
            FieldRule rule = new FieldRule();
            rule.apiName = apiName;
            rule.required = false;
            rules.add(rule);
        }
        return rules;
    }

    private static FieldCondition parseCondition(Object raw) {
        if (!(raw instanceof Map<String, Object>)) {
            return null;
        }
        Map<String, Object> rawMap = (Map<String, Object>) raw;
        FieldCondition condition = new FieldCondition();
        condition.field = rawMap.get('field') == null ? null : String.valueOf(rawMap.get('field')).trim();
        condition.operator = rawMap.get('operator') == null
            ? 'notBlank'
            : String.valueOf(rawMap.get('operator')).trim();
        condition.value = rawMap.get('value');
        return String.isBlank(condition.field) ? null : condition;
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

    private static FieldDef buildFieldDef(FieldRule rule, Map<String, Schema.SObjectField> fieldMap) {
        FieldDef def = new FieldDef();
        def.apiName = rule.apiName;
        def.required = rule.required == true;
        def.isFile = isFileRule(rule);
        def.visibleWhen = rule.visibleWhen;
        def.requiredWhen = rule.requiredWhen;
        def.options = new List<PicklistOption>();

        if (def.isFile) {
            def.label = String.isNotBlank(rule.label) ? rule.label : 'Attachment';
            def.dataType = 'FILE';
            return def;
        }

        if (!fieldMap.containsKey(rule.apiName)) {
            return null;
        }
        Schema.DescribeFieldResult describe = fieldMap.get(rule.apiName).getDescribe();
        if (!describe.isAccessible()) {
            return null;
        }
        def.label = String.isNotBlank(rule.label) ? rule.label : describe.getLabel();
        def.dataType = String.valueOf(describe.getType());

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

    private static Boolean isFileRule(FieldRule rule) {
        return rule != null && FILE_TYPE.equalsIgnoreCase(rule.type);
    }

    private static Boolean isRuleVisible(FieldRule rule, Map<String, Object> values) {
        if (rule == null || rule.visibleWhen == null) {
            return true;
        }
        return evaluateCondition(rule.visibleWhen, values);
    }

    private static Boolean isRuleRequired(FieldRule rule, Map<String, Object> values) {
        if (rule == null) {
            return false;
        }
        if (rule.requiredWhen != null) {
            return evaluateCondition(rule.requiredWhen, values);
        }
        return rule.required == true;
    }

    private static Boolean evaluateCondition(FieldCondition condition, Map<String, Object> values) {
        if (condition == null || String.isBlank(condition.field)) {
            return true;
        }
        Object raw = values == null ? null : values.get(condition.field);
        String op = String.isBlank(condition.operator) ? 'notBlank' : condition.operator.toLowerCase();

        if (op == 'notblank') {
            return !isBlankValue(raw);
        }
        if (op == 'blank') {
            return isBlankValue(raw);
        }
        if (op == 'equals') {
            return String.valueOf(raw) == String.valueOf(condition.value);
        }
        if (op == 'notequals') {
            return String.valueOf(raw) != String.valueOf(condition.value);
        }
        return !isBlankValue(raw);
    }

    private static Boolean isBlankValue(Object raw) {
        if (raw == null) {
            return true;
        }
        if (raw instanceof String) {
            return String.isBlank((String) raw);
        }
        if (raw instanceof List<Object>) {
            return ((List<Object>) raw).isEmpty();
        }
        return false;
    }

    private static Object serializeValue(
        Implementation_Request__c request,
        String apiName,
        Map<String, Schema.SObjectField> fieldMap
    ) {
        if (request == null || !fieldMap.containsKey(apiName)) {
            return null;
        }
        Object raw;
        try {
            raw = request.get(apiName);
        } catch (Exception e) {
            return null;
        }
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
        if (
            fieldType == Schema.DisplayType.Double ||
            fieldType == Schema.DisplayType.Currency ||
            fieldType == Schema.DisplayType.Percent
        ) {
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

    private static AuraHandledException auraError(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }

    private class ConfigIndex {
        public List<Implementation_Product_Config__mdt> all;
        public Map<String, Implementation_Product_Config__mdt> byCode;
        public Map<String, Implementation_Product_Config__mdt> byName;
    }

    private class FieldRule {
        public String apiName;
        public String label;
        public String type;
        public Boolean required;
        public FieldCondition visibleWhen;
        public FieldCondition requiredWhen;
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
        @AuraEnabled public Boolean isComplete;
        @AuraEnabled public Boolean hasFile;
        @AuraEnabled public Integer fileCount;
        @AuraEnabled public List<FieldDef> fields;
        @AuraEnabled public Map<String, Object> values;
    }

    public class FieldDef {
        @AuraEnabled public String apiName;
        @AuraEnabled public String label;
        @AuraEnabled public String dataType;
        @AuraEnabled public Boolean required;
        @AuraEnabled public Boolean isFile;
        @AuraEnabled public FieldCondition visibleWhen;
        @AuraEnabled public FieldCondition requiredWhen;
        @AuraEnabled public List<PicklistOption> options;
    }

    public class FieldCondition {
        @AuraEnabled public String field;
        @AuraEnabled public String operator;
        @AuraEnabled public Object value;
    }

    public class PicklistOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
    }
}
