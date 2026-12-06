@IsTest
private class QuoteLineItemTriggerHandlerTest {
    @IsTest
    static void blocksAntivirusWhenQuoteHasNoComputer() {
        Quote quote = createQuote();
        PricebookEntry antivirus = createPricebookEntry('Antivírus Corporativo', null);

        Database.SaveResult result = Database.insert(quoteLine(quote.Id, antivirus), false);

        System.assertEquals(false, result.isSuccess());
        System.assertEquals(
            QuoteLineItemTriggerHandler.MISSING_COMPUTER_MESSAGE,
            result.getErrors()[0].getMessage()
        );
    }

    @IsTest
    static void allowsAntivirusAddedTogetherWithLaptop() {
        Quote quote = createQuote();
        PricebookEntry antivirus = createPricebookEntry('Antivirus', 'Software');
        PricebookEntry laptop = createPricebookEntry('Laptop Pro Bundle', 'Hardware');

        Database.SaveResult[] results = Database.insert(
            new List<QuoteLineItem>{
                quoteLine(quote.Id, antivirus),
                quoteLine(quote.Id, laptop)
            },
            false
        );

        System.assertEquals(true, results[0].isSuccess());
        System.assertEquals(true, results[1].isSuccess());
    }

    @IsTest
    static void allowsAntivirusWhenLaptopIsAlreadyOnTheQuote() {
        Quote quote = createQuote();
        insert quoteLine(quote.Id, createPricebookEntry('Laptop', 'Hardware'));

        Database.SaveResult result = Database.insert(
            quoteLine(quote.Id, createPricebookEntry('Antivirus', 'Software')),
            false
        );

        System.assertEquals(true, result.isSuccess());
    }

    @IsTest
    static void laptopAccessoryDoesNotSatisfyTheComputerRequirement() {
        Quote quote = createQuote();
        insert quoteLine(quote.Id, createPricebookEntry('Laptop Bag', 'Miscellaneous'));

        Database.SaveResult result = Database.insert(
            quoteLine(quote.Id, createPricebookEntry('Antivirus', 'Software')),
            false
        );

        System.assertEquals(false, result.isSuccess());
        System.assertEquals(
            QuoteLineItemTriggerHandler.MISSING_COMPUTER_MESSAGE,
            result.getErrors()[0].getMessage()
        );
    }

    @IsTest
    static void doesNotTreatAntivirusForNotebookAsTheRequiredComputer() {
        Quote quote = createQuote();

        Database.SaveResult result = Database.insert(
            quoteLine(quote.Id, createPricebookEntry('Antivírus para Notebook', null)),
            false
        );

        System.assertEquals(false, result.isSuccess());
        System.assertEquals(
            QuoteLineItemTriggerHandler.MISSING_COMPUTER_MESSAGE,
            result.getErrors()[0].getMessage()
        );
    }

    @IsTest
    static void ignoresProductsThatAreNotAntivirus() {
        Quote quote = createQuote();

        Database.SaveResult result = Database.insert(
            quoteLine(quote.Id, createPricebookEntry('Monitor', null)),
            false
        );

        System.assertEquals(true, result.isSuccess());
    }

    @IsTest
    static void validatesEachQuoteInTheSameInsert() {
        Quote quoteWithLaptop = createQuote();
        Quote quoteWithoutLaptop = createQuote();
        PricebookEntry antivirus = createPricebookEntry('Antivirus', 'Software');
        PricebookEntry laptop = createPricebookEntry('Laptop', 'Hardware');

        Database.SaveResult[] results = Database.insert(
            new List<QuoteLineItem>{
                quoteLine(quoteWithLaptop.Id, laptop),
                quoteLine(quoteWithLaptop.Id, antivirus),
                quoteLine(quoteWithoutLaptop.Id, antivirus)
            },
            false
        );

        System.assertEquals(true, results[0].isSuccess());
        System.assertEquals(true, results[1].isSuccess());
        System.assertEquals(false, results[2].isSuccess());
    }

    private static Quote createQuote() {
        Account account = new Account(Name = 'Conta teste');
        insert account;

        Id pricebookId = Test.getStandardPricebookId();
        update new Pricebook2(Id = pricebookId, IsActive = true);

        Opportunity opportunity = new Opportunity(
            Name = 'Oportunidade teste',
            AccountId = account.Id,
            StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30),
            Pricebook2Id = pricebookId
        );
        insert opportunity;

        Quote quote = new Quote(
            Name = 'Cotação teste',
            OpportunityId = opportunity.Id,
            Pricebook2Id = pricebookId
        );
        insert quote;
        return quote;
    }

    private static PricebookEntry createPricebookEntry(String name, String family) {
        Product2 product = new Product2(Name = name, Family = family, IsActive = true);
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
