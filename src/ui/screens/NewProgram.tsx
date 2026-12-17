import { useLiveQuery } from 'dexie-react-hooks';
import { useState } from 'react';
import { db } from '../../db/db';
import { copyProgram, createProgram, deleteProgram, listDrafts, listSavedTemplates } from '../../db/repo';
import { BUILTIN_TEMPLATES, createFromTemplate, type BuiltinTemplate } from '../../db/templates';
import { EQUIPMENT_FILTERS, LEVELS, byType, daysPerWeek, liftsOf, matches, minutesText, type ProgramFilters } from '../../domain/templateInfo';
import { withUndo } from '../toast';
import { useCanEdit } from '../../sync/status';
import { PROGRAM_TYPES } from '../../domain/programState';
import type { ProgramType } from '../../domain/types';
import { FilterChips, TemplateCard, TemplateContents, TemplateSection } from '../components/templates';
import { BottomSheet, Button, Empty, Field, Header, NumberInput, Segmented, inputCls } from '../components/ui';
import { cx } from '../format';
import { run, useAccountSettings } from '../hooks';
import { go } from '../router';

/** The space's saved templates, with how many days each has. */
async function savedWithDays() {
  const programs = await listSavedTemplates();
  const days = await db.days.where('programId').anyOf(programs.map((p) => p.id)).toArray();
  return programs.map((p) => ({ ...p, days: days.filter((d) => d.programId === p.id && d.deletedAt === undefined).length }));
}

type Pick = { kind: 'builtin'; id: string } | { kind: 'saved'; id: string } | null;

/**
 * New program: from scratch, or from a built-in or saved template. This makes a draft and opens
 * it in the program editor, where it's created (and made active, or not) once it looks right.
 */
export function NewProgram({ templateId, programName }: { templateId?: string; programName?: string }) {
  const canEdit = useCanEdit();
  const drafts = useLiveQuery(listDrafts, []);
  const saved = useLiveQuery(savedWithDays, []);
  const [mode, setMode] = useState<'scratch' | 'template'>(templateId ? 'template' : 'scratch');
  const linked = BUILTIN_TEMPLATES.find((t) => t.id === templateId);
  const [name, setName] = useState((linked && programName) || linked?.name || '');
  const [weeks, setWeeks] = useState<number | undefined>(6);
  const [pickLabel, setPickLabel] = useState(linked?.name);
  const [type, setType] = useState<ProgramType>('strength');
  const [busy, setBusy] = useState(false);
  const [picked, setPick] = useState<Pick>(linked ? { kind: 'builtin', id: linked.id } : null);
  const [filters, setFilters] = useState<ProgramFilters>({});
  const [shown, setShown] = useState<BuiltinTemplate>();
  const unit = useAccountSettings()?.unit;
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
  const filtered = BUILTIN_TEMPLATES.filter((t) => matches(t, filters));
  const mine = (saved ?? []).filter((t) => filters.days === undefined || t.days === filters.days);
  // A pick the filters hide doesn't count, until they show it again.
  const pick = picked && (picked.kind === 'builtin' ? filtered : mine).some((t) => t.id === picked.id) ? picked : null;
  const builtin = mode === 'template' && pick?.kind === 'builtin' ? BUILTIN_TEMPLATES.find((t) => t.id === pick.id) : undefined;
  const weighted = builtin !== undefined && liftsOf(builtin).length > 0;
  const start = async () => {
    if (builtin && weighted) {
      // Back from the start weights comes back to this template and name, not to an empty form.
      go({ name: 'new', templateId: builtin.id, programName: name.trim() }, true);
      go({ name: 'startWeights', templateId: builtin.id, programName: name.trim() });
      return;
    }
    let id: string;
    if (mode === 'scratch') id = await createProgram({ name: name.trim(), weeks: Math.round(weeks ?? 6), isTemplate: false, draft: true, type });
    else if (builtin) id = await createFromTemplate(builtin, name.trim(), { draft: true, unit });
    else if (pick?.kind === 'saved') id = await copyProgram(pick.id, { name: name.trim(), isTemplate: false, draft: true });
    else return;
    go({ name: 'edit', programId: id });
  };
  const choose = (p: NonNullable<Pick>, label: string) => {
    setPick(p);
    // A name that's only the last pick's goes with it; a typed one stays.
    if (!name.trim() || name === pickLabel) setName(label);
    setPickLabel(label);
  };
  const toggle = <K extends keyof ProgramFilters>(k: K, v: ProgramFilters[K]) => setFilters((f) => ({ ...f, [k]: f[k] === v ? undefined : v }));
  const dayCounts = [...new Set([...BUILTIN_TEMPLATES.map(daysPerWeek), ...(saved ?? []).map((t) => t.days)])].filter((n) => n > 0).sort((a, b) => a - b);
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
                  <Button label={`discard ${d.name}`} variant="ghost" onClick={() => run(withUndo(`“${d.name}” discarded`, () => deleteProgram(d.id)))}>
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
          <>
            <FilterChips
              label="filter templates"
              chips={[
                ...dayCounts.map((n) => ({ label: `${n} day${n === 1 ? '' : 's'}`, on: filters.days === n, toggle: () => toggle('days', n) })),
                ...LEVELS.map((l) => ({ label: l, on: filters.level === l, toggle: () => toggle('level', l) })),
                ...EQUIPMENT_FILTERS.map((q) => ({ label: q, on: filters.equipment === q, toggle: () => toggle('equipment', q) })),
              ]}
            />
            {filtered.length === 0 && mine.length === 0 && (
              <Empty>
                no templates match.{' '}
                <button type="button" className="h-11 font-semibold text-ink underline" onClick={() => setFilters({})}>
                  clear filters
                </button>
              </Empty>
            )}
            {mine.length > 0 && (
              <TemplateSection title="your templates">
                {(filters.level || filters.equipment) && <p className="text-sm text-dim">your templates aren't filtered by level or equipment.</p>}
                <ul className="flex flex-col gap-2">
                  {mine.map((t) => (
                    <TemplateCard
                      key={t.id}
                      title={t.name}
                      meta={`${t.type ?? 'strength'} · ${t.days} day${t.days === 1 ? '' : 's'} · ${t.weeks} weeks`}
                      picked={pick?.id === t.id}
                      onPick={() => choose({ kind: 'saved', id: t.id }, t.name)}
                    />
                  ))}
                </ul>
              </TemplateSection>
            )}
            {byType(filtered).map(([section, list]) => (
              <TemplateSection key={section} title={section}>
                <ul className="flex flex-col gap-2">
                  {list.map((t) => (
                    <TemplateCard
                      key={t.id}
                      title={t.name}
                      meta={`${t.weeks} weeks · ${t.level} · ${minutesText(t.days.map((d) => d.exercises))}`}
                      summary={t.summary}
                      picked={pick?.id === t.id}
                      onPick={() => choose({ kind: 'builtin', id: t.id }, t.name)}
                      onInfo={() => setShown(t)}
                    />
                  ))}
                </ul>
              </TemplateSection>
            ))}
          </>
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
        {/* Within reach once a template is picked, however far down the list it is. */}
        <div className={cx('flex flex-col', mode === 'template' && pick && 'sticky bottom-24 z-10')}>
          <Button variant="primary" size="lg" disabled={busy || !name.trim() || (mode === 'template' ? !pick : !(weeks && weeks >= 1 && weeks <= 104))} onClick={() => {
              setBusy(true);
              run(start().finally(() => setBusy(false)));
            }}
          >
            {weighted ? 'next: start weights' : 'next: edit program'}
          </Button>
        </div>
        <p className="text-center text-sm text-dim">you can change anything before the program is created.</p>
      </main>
      {shown && (
        <BottomSheet open onClose={() => setShown(undefined)} title={shown.name}>
          <TemplateContents summary={shown.summary} about={shown.about} equipment={shown.equipment} days={shown.days} unit={unit ?? 'lb'} />
          <Button
            variant="primary"
            size="lg"
            onClick={() => {
              choose({ kind: 'builtin', id: shown.id }, shown.name);
              setShown(undefined);
            }}
          >
            use this template
          </Button>
        </BottomSheet>
      )}
    </>
  );
}
