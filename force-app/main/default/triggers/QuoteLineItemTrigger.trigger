trigger QuoteLineItemTrigger on QuoteLineItem (before insert) {
    QuoteLineItemTriggerHandler.beforeInsert(Trigger.new);
}
