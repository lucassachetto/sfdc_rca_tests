@IsTest
private class ImplementationRequestControllerTest {
    @IsTest
    static void getFormDataReturnsEmptyWhenNoImplementationLines() {
        Quote quote = createQuote();
        PricebookEntry entry = createPricebookEntry('Regular Product', 'REG-1', false);
        insert quoteLine(quote.Id, entry, false);

        Test.startTest();
        ImplementationRequestController.FormPayload payload =
            ImplementationRequestController.getFormData(quote.Id);
        Test.stopTest();

        System.assertEquals(false, payload.hasImplementationProducts);
        System.assertEquals(0, payload.count);
        System.assertEquals(0, payload.products.size());
    }

    @IsTest
    static void getFormDataAndSaveRequestForConfiguredProduct() {
        Quote quote = createQuote();
        PricebookEntry entry = createPricebookEntry('Sample Implementation Product', 'IMPL-SAMPLE', true);
        QuoteLineItem line = quoteLine(quote.Id, entry, true);
        insert line;

        Test.startTest();
        ImplementationRequestController.FormPayload payload =
            ImplementationRequestController.getFormData(quote.Id);

        System.assertEquals(true, payload.hasImplementationProducts);
        System.assertEquals(1, payload.products.size());
        System.assertEquals(true, payload.products[0].hasConfig);
        System.assert(payload.products[0].fields.size() >= 3);

        ImplementationRequestController.FieldDef goLive;
        for (ImplementationRequestController.FieldDef field : payload.products[0].fields) {
            if (field.apiName == 'Go_Live_Date__c') {
                goLive = field;
            }
        }
        System.assertNotEquals(null, goLive);
        System.assertEquals(true, goLive.required);

        Map<String, Object> values = new Map<String, Object>{
            'Go_Live_Date__c' => String.valueOf(Date.today().addDays(14)),
            'Priority__c' => 'High',
            'Scope_Areas__c' => new List<String>{ 'Billing', 'Support' }
        };
        String requestsJson = JSON.serialize(
            new List<Map<String, Object>>{
                new Map<String, Object>{
                    'quoteLineId' => line.Id,
                    'productId' => entry.Product2Id,
                    'values' => values
                }
            }
        );
        ImplementationRequestController.saveRequests(quote.Id, requestsJson);
        Test.stopTest();

        List<Implementation_Request__c> requests = [
            SELECT Id, Quote__c, QuoteLine__c, Product2__c, Go_Live_Date__c, Priority__c, Scope_Areas__c, Is_Complete__c
            FROM Implementation_Request__c
            WHERE Quote__c = :quote.Id
        ];
        System.assertEquals(1, requests.size());
        System.assertEquals(line.Id, requests[0].QuoteLine__c);
        System.assertEquals(entry.Product2Id, requests[0].Product2__c);
        System.assertEquals(Date.today().addDays(14), requests[0].Go_Live_Date__c);
        System.assertEquals('High', requests[0].Priority__c);
        System.assertEquals('Billing;Support', requests[0].Scope_Areas__c);
        System.assertEquals(true, requests[0].Is_Complete__c);

        values.put('Priority__c', 'Low');
        requestsJson = JSON.serialize(
            new List<Map<String, Object>>{
                new Map<String, Object>{
                    'quoteLineId' => line.Id,
                    'productId' => entry.Product2Id,
                    'requestId' => requests[0].Id,
                    'values' => values
                }
            }
        );
        ImplementationRequestController.saveRequests(quote.Id, requestsJson);

        requests = [
            SELECT Id, Priority__c, Is_Complete__c
            FROM Implementation_Request__c
            WHERE Quote__c = :quote.Id
        ];
        System.assertEquals(1, requests.size());
        System.assertEquals('Low', requests[0].Priority__c);
        System.assertEquals(true, requests[0].Is_Complete__c);
    }

    @IsTest
    static void conditionalRequiredKeepsRequestIncomplete() {
        Quote quote = createQuote();
        PricebookEntry entry = createPricebookEntry('Sample Implementation Product', 'IMPL-SAMPLE', true);
        QuoteLineItem line = quoteLine(quote.Id, entry, true);
        insert line;

        Map<String, Object> values = new Map<String, Object>{
            'Go_Live_Date__c' => String.valueOf(Date.today().addDays(7)),
            'Priority__c' => 'High'
            // Scope_Areas__c intentionally omitted while Priority is set.
        };

        Test.startTest();
        ImplementationRequestController.saveRequests(
            quote.Id,
            JSON.serialize(
                new List<Map<String, Object>>{
                    new Map<String, Object>{
                        'quoteLineId' => line.Id,
                        'productId' => entry.Product2Id,
                        'values' => values
                    }
                }
            )
        );
        Test.stopTest();

        Implementation_Request__c request = [
            SELECT Is_Complete__c, Scope_Areas__c
            FROM Implementation_Request__c
            WHERE Quote__c = :quote.Id
            LIMIT 1
        ];
        System.assertEquals(false, request.Is_Complete__c);
    }

    @IsTest
    static void ensureRequestCreatesRecordAndFileCompletesFileOnlyProduct() {
        Quote quote = createQuote();
        PricebookEntry entry = createPricebookEntry('Sample File Only Product', 'IMPL-FILE', true);
        QuoteLineItem line = quoteLine(quote.Id, entry, true);
        insert line;

        Test.startTest();
        ImplementationRequestController.FormPayload payload =
            ImplementationRequestController.getFormData(quote.Id);
        System.assertEquals(true, payload.products[0].hasConfig);
        System.assertEquals(1, payload.products[0].fields.size());
        System.assertEquals(true, payload.products[0].fields[0].isFile);

        Id requestId = ImplementationRequestController.ensureRequest(quote.Id, line.Id, entry.Product2Id);
        System.assertNotEquals(null, requestId);

        Implementation_Request__c beforeFile = [
            SELECT Is_Complete__c
            FROM Implementation_Request__c
            WHERE Id = :requestId
        ];
        System.assertEquals(false, beforeFile.Is_Complete__c);

        ContentVersion version = new ContentVersion(
            Title = 'Implementation Doc',
            PathOnClient = 'implementation.txt',
            VersionData = Blob.valueOf('sample'),
            IsMajorVersion = true
        );
        insert version;
        Id contentDocumentId = [
            SELECT ContentDocumentId
            FROM ContentVersion
            WHERE Id = :version.Id
        ]
        .ContentDocumentId;
        insert new ContentDocumentLink(
            ContentDocumentId = contentDocumentId,
            LinkedEntityId = requestId,
            ShareType = 'V',
            Visibility = 'AllUsers'
        );

        Boolean complete = ImplementationRequestController.refreshCompleteness(requestId);
        Test.stopTest();

        System.assertEquals(true, complete);
        System.assertEquals(
            true,
            [SELECT Is_Complete__c FROM Implementation_Request__c WHERE Id = :requestId].Is_Complete__c
        );
    }

    @IsTest
    static void deletingQuoteLineCascadesImplementationRequest() {
        Quote quote = createQuote();
        PricebookEntry entry = createPricebookEntry('Sample Implementation Product', 'IMPL-SAMPLE', true);
        QuoteLineItem line = quoteLine(quote.Id, entry, true);
        insert line;

        insert new Implementation_Request__c(
            Quote__c = quote.Id,
            QuoteLine__c = line.Id,
            Product2__c = entry.Product2Id,
            Go_Live_Date__c = Date.today()
        );

        Test.startTest();
        delete line;
        Test.stopTest();

        Integer remaining = [
            SELECT COUNT()
            FROM Implementation_Request__c
            WHERE Quote__c = :quote.Id
        ];
        System.assertEquals(0, remaining);
    }

    private static Quote createQuote() {
        Account account = new Account(Name = 'Impl Account');
        insert account;

        Id pricebookId = Test.getStandardPricebookId();
        update new Pricebook2(Id = pricebookId, IsActive = true);

        Opportunity opportunity = new Opportunity(
            Name = 'Impl Opportunity',
            AccountId = account.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30),
            Pricebook2Id = pricebookId
        );
        insert opportunity;

        Quote quote = new Quote(
            Name = 'Impl Quote',
            OpportunityId = opportunity.Id,
            Pricebook2Id = pricebookId
        );
        insert quote;
        return quote;
    }

    private static PricebookEntry createPricebookEntry(String name, String code, Boolean requiresImplementation) {
        Product2 product = new Product2(
            Name = name,
            ProductCode = code,
            IsActive = true,
            Requires_Implementation__c = requiresImplementation
        );
        insert product;

        PricebookEntry entry = new PricebookEntry(
            Pricebook2Id = Test.getStandardPricebookId(),
            Product2Id = product.Id,
            UnitPrice = 10,
            IsActive = true
        );
        insert entry;
        return entry;
    }

    private static QuoteLineItem quoteLine(Id quoteId, PricebookEntry entry, Boolean requiresImplementation) {
        return new QuoteLineItem(
            QuoteId = quoteId,
            PricebookEntryId = entry.Id,
            Quantity = 1,
            UnitPrice = entry.UnitPrice,
            Requires_Implementation__c = requiresImplementation
        );
    }
}
