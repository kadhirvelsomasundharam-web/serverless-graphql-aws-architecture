import { ApolloServer } from '@apollo/server';
import { handlers, startServerAndCreateLambdaHandler } from '@as-integrations/aws-lambda';
import { APIGatewayProxyEvent, APIGatewayProxyResult, Context } from 'aws-lambda';
import {
  GraphQLRequestPayload,
  forwardToFargate,
  isComplexGraphQLOperation,
} from '../lib/fargateRouter';
import { createResolvers, typeDefs } from '../lib/graphqlSchema';
import { LambdaItemRepository, createLambdaItemRepository } from '../lib/itemRepository';
import { getDbPool } from '../lib/secretsDb';

export interface QueryHandlerDeps {
  repository?: LambdaItemRepository;
  forwarder?: typeof forwardToFargate;
}

function parseGraphQLPayload(event: APIGatewayProxyEvent): GraphQLRequestPayload | null {
  if (event.httpMethod === 'GET' && event.queryStringParameters?.query) {
    return {
      query: event.queryStringParameters.query,
      operationName: event.queryStringParameters.operationName,
      variables: event.queryStringParameters.variables
        ? (JSON.parse(event.queryStringParameters.variables) as Record<string, unknown>)
        : undefined,
    };
  }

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

export function createQueryHandler(deps: QueryHandlerDeps = {}) {
  const repository = deps.repository ?? createLambdaItemRepository(getDbPool);
  const forwarder = deps.forwarder ?? forwardToFargate;

  const server = new ApolloServer({
    typeDefs,
    resolvers: createResolvers(repository),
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
      const payload = parseGraphQLPayload(event);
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
          errors: [{ message: error instanceof Error ? error.message : 'Invalid GraphQL request' }],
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

export const handler = createQueryHandler();
