// Vite substitutes this module only for the isolated Chromium peer.
// Never send draft arguments, goals or version probes to a hosted project.
import { supabase } from '../supabase';
import type { SpaceProtocol } from '../spaceProtocol';
import { goalRemote, requireCompatible, type Call } from './protocol';
import { syncGoals } from './ordinary';

export async function spaceProtocol(account: string, checkAccount: () => void): Promise<SpaceProtocol> {
  const client = supabase();
  if (!client || !/^http:\/\/127\.0\.0\.1:\d+$/.test(location.origin) ||
      import.meta.env.VITE_SUPABASE_URL !== location.origin) throw new Error('expected the isolated browser peer');
  const call: Call = async (name, args) => {
    checkAccount();
    const { data, error } = await client.rpc(name, args);
    checkAccount();
    if (error) throw Object.assign(new Error('could not sync this space. retry when connected.'), { code: error.code });
    return data;
  };
  const remote = (id: string) => goalRemote(account, id, call, checkAccount);
  await requireCompatible(call);
  return { remote, sync: (d, id, options) => syncGoals(d, remote(id), options) };
}
