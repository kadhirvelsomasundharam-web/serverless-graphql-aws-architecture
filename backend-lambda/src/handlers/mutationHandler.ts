import { ApolloServer } from '@apollo/server';
import { handlers, startServerAndCreateLambdaHandler } from '@as-integrations/aws-lambda';
import { PublishCommand, SNSClient } from '@aws-sdk/client-sns';
import { APIGatewayProxyEvent, APIGatewayProxyResult, Context } from 'aws-lambda';
import {
  GraphQLRequestPayload,
  forwardToFargate,
  isComplexGraphQLOperation,
} from '../lib/fargateRouter';
import { MutationEventPublisher, createResolvers, typeDefs } from '../lib/graphqlSchema';
import { LambdaItemRepository, createLambdaItemRepository } from '../lib/itemRepository';
import { getDbPool } from '../lib/secretsDb';

const snsClient = new SNSClient({});

export interface MutationHandlerDeps {
  repository?: LambdaItemRepository;
  publisher?: MutationEventPublisher;
  forwarder?: typeof forwardToFargate;
}

function createSnsPublisher(topicArn = process.env.NOTIFICATION_TOPIC_ARN): MutationEventPublisher {
  return {
    async publish(eventType, payload) {
      if (!topicArn) {
        return;
      }
      await snsClient.send(
        new PublishCommand({
          TopicArn: topicArn,
          Message: JSON.stringify({
            eventType,
            item: payload,
            timestamp: new Date().toISOString(),
          }),
        })
      );
    },
  };
}

function parseBody(event: APIGatewayProxyEvent): GraphQLRequestPayload | null {
  if (!event.body) {
    return null;
  }
  const rawBody = event.isBase64Encoded
    ? Buffer.from(event.body, 'base64').toString('utf8')
    : event.body;
  const parsed = JSON.parse(rawBody) as Partial<GraphQLRequestPayload>;
  if (!parsed.query) {
    return null;
  }
  return {
    query: parsed.query,
    operationName: parsed.operationName,
    variables: parsed.variables,
  };
}

export function createMutationHandler(deps: MutationHandlerDeps = {}) {
  const repository = deps.repository ?? createLambdaItemRepository(getDbPool);
  const publisher = deps.publisher ?? createSnsPublisher();
  const forwarder = deps.forwarder ?? forwardToFargate;

  const server = new ApolloServer({
    typeDefs,
    resolvers: createResolvers(repository, publisher),
  });

  const apolloLambda = startServerAndCreateLambdaHandler(
    server,
    handlers.createAPIGatewayProxyEventRequestHandler()
  );

  return async (
    event: APIGatewayProxyEvent,
    context: Context
  ): Promise<APIGatewayProxyResult> => {
    try {
      const payload = parseBody(event);
      if (payload && isComplexGraphQLOperation(payload.query, payload.operationName)) {
        const upstream = await forwarder(payload);
        return {
          statusCode: upstream.statusCode,
          headers: {
            'content-type': upstream.headers['content-type'],
            'access-control-allow-origin': process.env.ALLOWED_ORIGIN ?? '*',
            'x-graphql-upstream': upstream.headers['x-graphql-upstream'],
          },
          body: upstream.body,
        };
      }
    } catch (error) {
      return {
        statusCode: 400,
        headers: {
          'content-type': 'application/json',
          'access-control-allow-origin': process.env.ALLOWED_ORIGIN ?? '*',
        },
        body: JSON.stringify({
          errors: [{ message: error instanceof Error ? error.message : 'Invalid GraphQL mutation' }],
        }),
      };
    }

    const result = (await apolloLambda(event, context, () => undefined)) as APIGatewayProxyResult;
    return {
      ...result,
      headers: {
        ...result.headers,
        'access-control-allow-origin': process.env.ALLOWED_ORIGIN ?? '*',
      },
    };
  };
}

export const handler = createMutationHandler();
