import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { db } from '../../db/db';
import { copyProgram, createProgram, getActiveProgramId, setActiveProgram } from '../../db/repo';
import { BUILTIN_TEMPLATES, createFromTemplate } from '../../db/templates';
import { useCanEdit } from '../../sync/status';
import { Button, Empty, Field, Header, NumberInput, Segmented, inputCls } from '../components/ui';
import { cx } from '../format';
import { run } from '../hooks';
import { go } from '../router';

type Pick = { kind: 'builtin'; id: string } | { kind: 'saved'; id: string } | null;

/** New program: from scratch, or from a built-in or saved template. */
export function NewProgram() {
  const canEdit = useCanEdit();
  const saved = useLiveQuery(async () => (await db.programs.toArray()).filter((p) => p.isTemplate && p.deletedAt === undefined), []);
  const [mode, setMode] = useState<'scratch' | 'template'>('scratch');
  const [name, setName] = useState('');
  const [weeks, setWeeks] = useState<number | undefined>(6);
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
  const create = async () => {
    let id: string;
    if (mode === 'scratch') id = await createProgram({ name: name.trim(), weeks: Math.round(weeks ?? 6), isTemplate: false });
    else if (pick?.kind === 'builtin')
      id = await createFromTemplate(
        BUILTIN_TEMPLATES.find((t) => t.id === pick.id)!,
        name.trim(),
      );
    else if (pick?.kind === 'saved') id = await copyProgram(pick.id, { name: name.trim(), isTemplate: false });
    else return;
    if (mode === 'template' || !(await getActiveProgramId())) await setActiveProgram(id);
    go(mode === 'scratch' ? { name: 'edit', programId: id } : { name: 'today' }, true);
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
            {BUILTIN_TEMPLATES.map((t) => card(t.id, { kind: 'builtin', id: t.id }, t.name, t.description))}
            {(saved ?? []).map((t) => card(t.id, { kind: 'saved', id: t.id }, t.name, `your template · ${t.weeks} weeks`))}
          </ul>
        )}
        <Field label="name">
          <input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} />
        </Field>
        {mode === 'scratch' && (
          <Field label="weeks">
            <NumberInput label="weeks" className="h-12 text-lg" value={weeks} onChange={setWeeks} />
          </Field>
        )}
        <Button variant="primary" size="lg" disabled={!name.trim() || (mode === 'template' ? !pick : !(weeks && weeks >= 1 && weeks <= 104))} onClick={() => run(create())}>
          create program
        </Button>
      </main>
    </>
  );
}
