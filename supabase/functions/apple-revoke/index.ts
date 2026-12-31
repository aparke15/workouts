// Deno entry point. Everything worth testing is in revoke.ts (scripts/apple-revoke/revoke.test.ts).
// Setup and deployment: ios/docs/apple-sign-in.md.
import { handle } from './revoke.ts';

declare const Deno: { env: { get(name: string): string | undefined }; serve(handler: (request: Request) => Promise<Response>): void };

Deno.serve((request) => handle(request, (name) => Deno.env.get(name)));
