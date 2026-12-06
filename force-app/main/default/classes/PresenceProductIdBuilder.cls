public with sharing class PresenceProductIdBuilder {
    public class Request {
        @InvocableVariable(required=true label='Quote Id')
        public Id quoteId;

        @InvocableVariable(label='Excluded Quote Line Id')
        public Id excludedLineId;
    }

    @InvocableMethod(
        label='Rebuild Presence Product Ids'
        description='Rewrites Quote.PresenceProductIds__c from the quote lines. An empty quote is stored as a single semicolon.'
        category='Quote'
    )
    public static void rebuild(List<Request> requests) {
        Map<Id, Set<Id>> excludedLinesByQuote = new Map<Id, Set<Id>>();
        if (requests == null) {
            return;
        }
        for (Request request : requests) {
            if (request == null || request.quoteId == null) {
                continue;
            }
            if (!excludedLinesByQuote.containsKey(request.quoteId)) {
                excludedLinesByQuote.put(request.quoteId, new Set<Id>());
            }
            if (request.excludedLineId != null) {
                excludedLinesByQuote.get(request.quoteId).add(request.excludedLineId);
            }
        }
        if (!excludedLinesByQuote.isEmpty()) {
            rebuildQuotes(excludedLinesByQuote);
        }
    }

    @TestVisible
    private static void rebuildQuotes(Map<Id, Set<Id>> excludedLinesByQuote) {
        Set<Id> quoteIds = excludedLinesByQuote.keySet();
        Map<Id, List<String>> productIdsByQuote = new Map<Id, List<String>>();
        for (Id quoteId : quoteIds) {
            productIdsByQuote.put(quoteId, new List<String>());
        }

        for (QuoteLineItem line : [
            SELECT QuoteId, Product2Id
            FROM QuoteLineItem
            WHERE QuoteId IN :quoteIds AND Product2Id != null
        ]) {
            Set<Id> excludedLines = excludedLinesByQuote.get(line.QuoteId);
            if (excludedLines != null && excludedLines.contains(line.Id)) {
                continue;
            }
            productIdsByQuote.get(line.QuoteId).add(String.valueOf(line.Product2Id));
        }

        Map<Id, Quote> currentQuotes = new Map<Id, Quote>([
            SELECT PresenceProductIds__c
            FROM Quote
            WHERE Id IN :quoteIds
        ]);
        List<Quote> updates = new List<Quote>();
        for (Id quoteId : productIdsByQuote.keySet()) {
            String value = toPresenceValue(productIdsByQuote.get(quoteId));
            Quote currentQuote = currentQuotes.get(quoteId);
            if (currentQuote != null && currentQuote.PresenceProductIds__c != value) {
                updates.add(new Quote(Id = quoteId, PresenceProductIds__c = value));
            }
        }
        if (!updates.isEmpty()) {
            update updates;
        }
    }

    @TestVisible
    private static String toPresenceValue(List<String> productIds) {
        if (productIds == null || productIds.isEmpty()) {
            return ';';
        }
        productIds.sort();
        return ';' + String.join(productIds, ';') + ';';
    }
}
