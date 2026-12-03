import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { db } from '../../db/db';
import { copyProgram, createProgram, deleteProgram, listDrafts } from '../../db/repo';
import { BUILTIN_TEMPLATES, createFromTemplate } from '../../db/templates';
import { getAccountSettings } from '../../db/account';
import { undoable } from '../../db/undo';
import { useCanEdit } from '../../sync/status';
import { PROGRAM_TYPES } from '../../domain/programState';
import type { ProgramType } from '../../domain/types';
import { Button, Empty, Field, Header, NumberInput, Segmented, inputCls } from '../components/ui';
import { cx } from '../format';
import { run } from '../hooks';
import { go } from '../router';

type Pick = { kind: 'builtin'; id: string } | { kind: 'saved'; id: string } | null;

/**
 * New program: from scratch, or from a built-in or saved template. This makes a draft and opens
 * it in the program editor, where it's created (and made active, or not) once it looks right.
 */
export function NewProgram() {
  const canEdit = useCanEdit();
  const drafts = useLiveQuery(listDrafts, []);
  const saved = useLiveQuery(async () => (await db.programs.toArray()).filter((p) => p.isTemplate && !p.draft && p.deletedAt === undefined), []);
  const [mode, setMode] = useState<'scratch' | 'template'>('scratch');
  const [name, setName] = useState('');
  const [weeks, setWeeks] = useState<number | undefined>(6);
  const [type, setType] = useState<ProgramType>('strength');
  const [pick, setPick] = useState<Pick>(null);
  if (!canEdit) {
    return (
      <>
        <Header title="new program" back={{ name: 'today' }} />
        <div className="p-4">
          <Empty>your trainer builds your programs.</Empty>
        </div>
      </>
    );
  }
  const start = async () => {
    let id: string;
    if (mode === 'scratch') id = await createProgram({ name: name.trim(), weeks: Math.round(weeks ?? 6), isTemplate: false, draft: true, type });
    else if (pick?.kind === 'builtin') id = await createFromTemplate(BUILTIN_TEMPLATES.find((t) => t.id === pick.id)!, name.trim(), { draft: true, unit: (await getAccountSettings()).unit });
    else if (pick?.kind === 'saved') id = await copyProgram(pick.id, { name: name.trim(), isTemplate: false, draft: true });
    else return;
    go({ name: 'edit', programId: id });
  };
  const choose = (p: NonNullable<Pick>, label: string) => {
    setPick(p);
    if (!name.trim()) setName(label);
  };
  const card = (key: string, p: NonNullable<Pick>, title: string, sub: string) => (
    <li key={key}>
      <button
        type="button"
        aria-pressed={pick?.id === p.id}
        onClick={() => choose(p, title)}
        className={cx('w-full rounded-2xl border bg-panel p-4 text-left', pick?.id === p.id ? 'border-hit' : 'border-line')}
      >
        <span className="block text-lg font-bold">{title}</span>
        <span className="text-sm text-dim">{sub}</span>
      </button>
    </li>
  );
  return (
    <>
      <Header title="new program" back={{ name: 'today' }} />
      <main className="flex flex-col gap-4 p-4">
        {drafts && drafts.length > 0 && (
          <section aria-label="not created yet" className="flex flex-col gap-2">
            <div className="text-sm font-semibold uppercase tracking-wide text-dim">not created yet</div>
            <ul className="flex flex-col gap-2">
              {drafts.map((d) => (
                <li key={d.id} className="flex items-center gap-2 rounded-2xl border border-line bg-panel p-3">
                  <span className="min-w-0 flex-1">
                    <span className="block truncate font-bold">{d.name}</span>
                    <span className="text-sm text-dim">{d.weeks} weeks · started {new Date(d.createdAt).toLocaleDateString()}</span>
                  </span>
                  <Button label={`discard ${d.name}`} variant="ghost" onClick={() => run(undoable(`“${d.name}” discarded`, () => deleteProgram(d.id)))}>
                    discard
                  </Button>
                  <Button label={`continue ${d.name}`} onClick={() => go({ name: 'edit', programId: d.id })}>
                    continue
                  </Button>
                </li>
              ))}
            </ul>
          </section>
        )}
        <Segmented<'scratch' | 'template'>
          label="start from"
          value={mode}
          onChange={setMode}
          options={[
            { value: 'scratch', label: 'from scratch' },
            { value: 'template', label: 'from a template' },
          ]}
        />
        {mode === 'template' && (
          <ul className="flex flex-col gap-2">
            {BUILTIN_TEMPLATES.map((t) => card(t.id, { kind: 'builtin', id: t.id }, t.name, `${t.programType ?? 'strength'} · ${t.description}`))}
            {(saved ?? []).map((t) => card(t.id, { kind: 'saved', id: t.id }, t.name, `your ${t.type ?? 'strength'} template · ${t.weeks} weeks`))}
          </ul>
        )}
        <Field label="name">
          <input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} />
        </Field>
        {mode === 'scratch' && (
          <Segmented<ProgramType> label="type" value={type} onChange={setType} options={PROGRAM_TYPES.map((t) => ({ value: t, label: t }))} />
        )}
        {mode === 'scratch' && (
          <Field label="weeks">
            <NumberInput label="weeks" className="h-12 text-lg" value={weeks} onChange={setWeeks} />
          </Field>
        )}
        <Button variant="primary" size="lg" disabled={!name.trim() || (mode === 'template' ? !pick : !(weeks && weeks >= 1 && weeks <= 104))} onClick={() => run(start())}>
          next: edit program
        </Button>
        <p className="text-center text-sm text-dim">you can change anything before the program is created.</p>
      </main>
    </>
  );
}
