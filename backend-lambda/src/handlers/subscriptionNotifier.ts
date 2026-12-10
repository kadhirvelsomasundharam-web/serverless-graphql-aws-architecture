import { SNSEvent } from 'aws-lambda';

export interface ItemChangeEvent {
  eventType: 'ITEM_CREATED' | 'ITEM_UPDATED' | 'ITEM_DELETED';
  item: Record<string, unknown>;
  timestamp: string;
}

export interface SubscriptionEnvelope {
  type: 'GQL_DATA';
  payload: {
    data: {
      itemChanged: ItemChangeEvent;
    };
  };
}

export interface NotifierDeps {
  deliver?: (envelope: SubscriptionEnvelope) => Promise<void>;
}

export function formatSubscriptionEnvelope(rawMessage: string): SubscriptionEnvelope {
  const parsed = JSON.parse(rawMessage) as Partial<ItemChangeEvent>;
  if (!parsed.eventType || !parsed.item) {
    throw new Error('SNS notification message missing eventType or item payload');
  }

  return {
    type: 'GQL_DATA',
    payload: {
      data: {
        itemChanged: {
          eventType: parsed.eventType,
          item: parsed.item,
          timestamp: parsed.timestamp ?? new Date().toISOString(),
        },
      },
    },
  };
}

async function defaultDeliver(envelope: SubscriptionEnvelope): Promise<void> {
  const webhookUrl = process.env.SUBSCRIPTION_WEBHOOK_URL;
  if (webhookUrl) {
    const res = await fetch(webhookUrl, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify(envelope),
    });
    if (!res.ok) {
      throw new Error(`Subscription delivery failed with HTTP ${res.status}`);
    }
    return;
  }

  console.log(JSON.stringify({ level: 'info', event: 'subscription_notification', envelope }));
}

export function createSubscriptionNotifier(deps: NotifierDeps = {}) {
  const deliver = deps.deliver ?? defaultDeliver;

  return async (event: SNSEvent): Promise<{ processed: number; envelopes: SubscriptionEnvelope[] }> => {
    const envelopes: SubscriptionEnvelope[] = [];

    for (const record of event.Records) {
      const envelope = formatSubscriptionEnvelope(record.Sns.Message);
      await deliver(envelope);
      envelopes.push(envelope);
    }

    return {
      processed: envelopes.length,
      envelopes,
    };
  };
}

export const handler = createSubscriptionNotifier();
