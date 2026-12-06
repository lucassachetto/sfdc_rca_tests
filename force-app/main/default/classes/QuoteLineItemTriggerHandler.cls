public with sharing class QuoteLineItemTriggerHandler {
    @TestVisible
    private static final String MISSING_COMPUTER_MESSAGE =
        'Não é possível adicionar antivírus sem um notebook ou laptop na cotação.';

    public static void beforeInsert(List<QuoteLineItem> newLines) {
        if (newLines == null || newLines.isEmpty()) {
            return;
        }

        Map<Id, Product2> productByPricebookEntryId = productsByPricebookEntry(newLines);
        Map<Id, Product2> productById = productsById(newLines, productByPricebookEntryId);

        List<QuoteLineItem> antivirusLines = new List<QuoteLineItem>();
        Set<Id> quoteIds = new Set<Id>();
        Set<Id> quotesWithComputer = new Set<Id>();

        for (QuoteLineItem line : newLines) {
            if (line.QuoteId == null) {
                continue;
            }
            Product2 product = productFor(line, productByPricebookEntryId, productById);
            if (product == null) {
                continue;
            }
            if (isAntivirus(product)) {
                antivirusLines.add(line);
                quoteIds.add(line.QuoteId);
            } else if (isNotebookOrLaptop(product)) {
                quotesWithComputer.add(line.QuoteId);
            }
        }

        if (antivirusLines.isEmpty()) {
            return;
        }

        for (QuoteLineItem existingLine : [
            SELECT QuoteId, Product2.Name, Product2.Family
            FROM QuoteLineItem
            WHERE QuoteId IN :quoteIds
        ]) {
            if (isNotebookOrLaptop(existingLine.Product2)) {
                quotesWithComputer.add(existingLine.QuoteId);
            }
        }

        for (QuoteLineItem antivirusLine : antivirusLines) {
            if (!quotesWithComputer.contains(antivirusLine.QuoteId)) {
                antivirusLine.addError(MISSING_COMPUTER_MESSAGE);
            }
        }
    }

    private static Map<Id, Product2> productsByPricebookEntry(List<QuoteLineItem> newLines) {
        Set<Id> pricebookEntryIds = new Set<Id>();
        for (QuoteLineItem line : newLines) {
            if (line.PricebookEntryId != null) {
                pricebookEntryIds.add(line.PricebookEntryId);
            }
        }

        Map<Id, Product2> productByPricebookEntryId = new Map<Id, Product2>();
        if (pricebookEntryIds.isEmpty()) {
            return productByPricebookEntryId;
        }

        for (PricebookEntry entry : [
            SELECT Product2.Id, Product2.Name, Product2.Family
            FROM PricebookEntry
            WHERE Id IN :pricebookEntryIds
        ]) {
            productByPricebookEntryId.put(entry.Id, entry.Product2);
        }
        return productByPricebookEntryId;
    }

    private static Map<Id, Product2> productsById(
        List<QuoteLineItem> newLines,
        Map<Id, Product2> productByPricebookEntryId
    ) {
        Set<Id> productIds = new Set<Id>();
        for (QuoteLineItem line : newLines) {
            if (line.Product2Id != null) {
                productIds.add(line.Product2Id);
            }
        }
        for (Product2 product : productByPricebookEntryId.values()) {
            if (product != null && product.Id != null) {
                productIds.remove(product.Id);
            }
        }

        if (productIds.isEmpty()) {
            return new Map<Id, Product2>();
        }

        return new Map<Id, Product2>([
            SELECT Name, Family
            FROM Product2
            WHERE Id IN :productIds
        ]);
    }

    private static Product2 productFor(
        QuoteLineItem line,
        Map<Id, Product2> productByPricebookEntryId,
        Map<Id, Product2> productById
    ) {
        if (line.Product2Id != null && productById.containsKey(line.Product2Id)) {
            return productById.get(line.Product2Id);
        }
        if (line.PricebookEntryId != null) {
            return productByPricebookEntryId.get(line.PricebookEntryId);
        }
        return null;
    }

    @TestVisible
    private static Boolean isAntivirus(Product2 product) {
        return matches(product, new List<String>{ 'antivirus' });
    }

    @TestVisible
    private static Boolean isNotebookOrLaptop(Product2 product) {
        return product != null
            && !isAntivirus(product)
            && 'hardware'.equals(normalize(product.Family))
            && matchesName(product, new List<String>{ 'notebook', 'laptop' });
    }

    private static Boolean matches(Product2 product, List<String> tokens) {
        if (product == null) {
            return false;
        }
        String haystack = normalize(product.Name) + ' ' + normalize(product.Family);
        return containsToken(haystack, tokens);
    }

    private static Boolean matchesName(Product2 product, List<String> tokens) {
        if (product == null) {
            return false;
        }
        return containsToken(normalize(product.Name), tokens);
    }

    private static Boolean containsToken(String haystack, List<String> tokens) {
        for (String token : tokens) {
            if (haystack.contains(token)) {
                return true;
            }
        }
        return false;
    }

    private static String normalize(String value) {
        if (String.isBlank(value)) {
            return '';
        }
        return value.toLowerCase()
            .replace('á', 'a')
            .replace('à', 'a')
            .replace('ã', 'a')
            .replace('â', 'a')
            .replace('é', 'e')
            .replace('ê', 'e')
            .replace('í', 'i')
            .replace('ó', 'o')
            .replace('ô', 'o')
            .replace('õ', 'o')
            .replace('ú', 'u')
            .replace('ç', 'c');
    }
}
