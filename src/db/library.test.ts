import 'fake-indexeddb/auto';
import { beforeEach, describe, expect, it } from 'vitest';
import { db } from './db';
import { queueContribution, readOutbox, readShared, storeShared, writeOutbox } from './library';

beforeEach(async () => {
  await db.delete();
  await db.open();
});

describe('library outbox', () => {
  it('shows a queued suggestion as pending until the server has it', async () => {
    await queueContribution({ name: '  sled   push ', metric: 'time', muscles: ['quads'], equipment: ['other'] });
    await queueContribution({ name: 'Sled Push', metric: 'time', muscles: ['quads', 'calves'], equipment: [] });
    expect(await readOutbox()).toEqual([{ name: 'Sled Push', metric: 'time', muscles: ['quads', 'calves'], equipment: [] }]);
    expect((await readShared()).map((e) => [e.name, e.status, e.mine])).toEqual([['sled push', 'pending', true]]);

    // A refresh before it's sent keeps it; after it's sent, the server's copy replaces it.
    await storeShared([]);
    expect((await readShared()).map((e) => e.name)).toEqual(['Sled Push']);
    await writeOutbox([]);
    await storeShared([{ id: 'srv', name: 'Sled Push', metric: 'time', muscles: ['quads'], equipment: [], status: 'pending', mine: true }]);
    expect((await readShared()).map((e) => e.id)).toEqual(['srv']);
  });

  it('ignores suggestions that would never pass the server', async () => {
    await queueContribution({ name: '<b>', metric: 'time', muscles: [], equipment: [] });
    expect(await readOutbox()).toEqual([]);
  });

  it('keeps a valid how-to through outbox and storeShared, and drops an invalid how-to without dropping the suggestion', async () => {
    const howto = { setup: ['wedge bar in corner'], steps: ['press up and forward'], cues: ['ribs down'], mistakes: [] };
    await queueContribution({ name: 'landmine press', metric: 'weight_reps', muscles: ['front delts'], equipment: ['barbell'], howto });
    expect(await readOutbox()).toEqual([{ name: 'landmine press', metric: 'weight_reps', muscles: ['front delts'], equipment: ['barbell'], howto }]);
    expect((await readShared())[0]?.howto).toEqual(howto);

    await storeShared([]);
    expect((await readShared())[0]?.howto).toEqual(howto);

    // Invalid how-to (URL) is dropped, while the exercise suggestion itself is kept.
    await queueContribution({
      name: 'bad howto lift',
      metric: 'weight_reps',
      muscles: ['chest'],
      equipment: ['dumbbell'],
      howto: { setup: [], steps: ['visit https://example.com'], cues: [], mistakes: [] },
    });
    const outbox = await readOutbox();
    const bad = outbox.find((c) => c.name === 'bad howto lift');
    expect(bad).toBeDefined();
    expect(bad?.howto).toBeUndefined();
  });
});
