@IsTest
private class PresenceProductIdBuilderTest {
    @IsTest
    static void storesSemicolonWhenQuoteHasNoLines() {
        Quote quote = createQuote();

        PresenceProductIdBuilder.rebuild(new List<PresenceProductIdBuilder.Request>{
            request(quote.Id, null)
        });

        System.assertEquals(';', quotePresence(quote.Id));
    }

    @IsTest
    static void storesEighteenCharacterIdsWrappedInSemicolons() {
        Quote quote = createQuote();
        PricebookEntry firstEntry = createPricebookEntry('Monitor');
        PricebookEntry secondEntry = createPricebookEntry('Laptop');
        insert new List<QuoteLineItem>{
            quoteLine(quote.Id, firstEntry),
            quoteLine(quote.Id, secondEntry)
        };

        PresenceProductIdBuilder.rebuild(new List<PresenceProductIdBuilder.Request>{
            request(quote.Id, null)
        });

        String firstId = String.valueOf(firstEntry.Product2Id);
        String secondId = String.valueOf(secondEntry.Product2Id);
        List<String> ordered = new List<String>{ firstId, secondId };
        ordered.sort();
        System.assertEquals(18, firstId.length());
        System.assertEquals(';' + String.join(ordered, ';') + ';', quotePresence(quote.Id));
    }

    @IsTest
    static void beforeDeleteExcludesTheLineBeingRemoved() {
        Quote quote = createQuote();
        QuoteLineItem line = quoteLine(quote.Id, createPricebookEntry('Laptop'));
        insert line;

        PresenceProductIdBuilder.rebuild(new List<PresenceProductIdBuilder.Request>{
            request(quote.Id, line.Id)
        });

        System.assertEquals(';', quotePresence(quote.Id));
    }

    @IsTest
    static void beforeSaveFlowCopiesTheTriggerProductId() {
        Product2 affected = new Product2(Name = 'Antivirus', IsActive = true);
        Product2 triggerProduct = new Product2(Name = 'Laptop', IsActive = true);
        insert new List<Product2>{ affected, triggerProduct };

        ProductPresenceRule__c rule = new ProductPresenceRule__c(
            ProductId__c = affected.Id,
            TriggerProduct__c = triggerProduct.Id,
            Action__c = 'HideIfPresent',
            IsDisqualified__c = true,
            IsActive__c = true,
            Reason__c = 'Exige notebook na quote'
        );
        insert rule;

        rule = [
            SELECT TriggerProductId__c
            FROM ProductPresenceRule__c
            WHERE Id = :rule.Id
        ];
        System.assertEquals(String.valueOf(triggerProduct.Id), rule.TriggerProductId__c);
        System.assertEquals(18, rule.TriggerProductId__c.length());
    }

    @IsTest
    static void rejectsARuleWhoseTriggerAndAffectedProductMatch() {
        Product2 product = new Product2(Name = 'Laptop', IsActive = true);
        insert product;

        Database.SaveResult result = Database.insert(new ProductPresenceRule__c(
            ProductId__c = product.Id,
            TriggerProduct__c = product.Id,
            Action__c = 'HideIfPresent',
            IsDisqualified__c = true
        ), false);

        System.assertEquals(false, result.isSuccess());
    }

    private static PresenceProductIdBuilder.Request request(Id quoteId, Id excludedLineId) {
        PresenceProductIdBuilder.Request request = new PresenceProductIdBuilder.Request();
        request.quoteId = quoteId;
        request.excludedLineId = excludedLineId;
        return request;
    }

    private static String quotePresence(Id quoteId) {
        return [SELECT PresenceProductIds__c FROM Quote WHERE Id = :quoteId].PresenceProductIds__c;
    }

    private static Quote createQuote() {
        Account account = new Account(Name = 'Conta presence');
        insert account;

        Id pricebookId = Test.getStandardPricebookId();
        update new Pricebook2(Id = pricebookId, IsActive = true);

        Opportunity opportunity = new Opportunity(
            Name = 'Oportunidade presence',
            AccountId = account.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30),
            Pricebook2Id = pricebookId
        );
        insert opportunity;

        Quote quote = new Quote(
            Name = 'Cotacao presence',
            OpportunityId = opportunity.Id,
            Pricebook2Id = pricebookId
        );
        insert quote;
        return quote;
    }

    private static PricebookEntry createPricebookEntry(String name) {
        Product2 product = new Product2(Name = name, IsActive = true);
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

    private static QuoteLineItem quoteLine(Id quoteId, PricebookEntry entry) {
        return new QuoteLineItem(
            QuoteId = quoteId,
            PricebookEntryId = entry.Id,
            Quantity = 1,
            UnitPrice = entry.UnitPrice
        );
    }
}
