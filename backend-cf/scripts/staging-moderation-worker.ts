// Local Wrangler cannot resolve the production AI binding. Run the same model
// against the account's real inference endpoint for disposable staging posts.
import worker from '../src/index';

export default {
  fetch(request: Request, env: any, ctx: ExecutionContext) {
    const ai = {
      async run(model: string, payload: unknown) {
        if (model !== '@cf/meta/llama-guard-3-8b') throw Error('Unexpected staging classifier');
        const response = await fetch('https://api.cloudflare.com/client/v4/accounts/' + env.STAGING_AI_ACCOUNT + '/ai/run/' + model, {
          method: 'POST',
          headers: {Authorization: 'Bearer ' + env.STAGING_AI_TOKEN, 'Content-Type': 'application/json'},
          body: JSON.stringify(payload),
          signal: AbortSignal.timeout(15000),
        });
        if (!response.ok) throw Object.assign(Error('Staging inference unavailable'), {status: response.status});
        const envelope = await response.json() as {success: boolean; result?: unknown};
        if (!envelope.success || !envelope.result) throw Error('Missing staging inference verdict');
        return envelope.result;
      },
    };
    return worker.fetch(request, {...env, AI: ai}, ctx);
  },
};
