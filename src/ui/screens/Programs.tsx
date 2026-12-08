import { useEffect, useRef, useState } from 'react';
import type { Program } from '../../domain/types';
import { newId } from '../../db/db';
import { useLiveQuery } from 'dexie-react-hooks';
import { copyProgram, deleteProgram, endProgram, listRecentlyDeleted, programHasTraining, queueNext, restoreProgram, setActiveProgram, setInactive, type ProgramEntry } from '../../db/repo';
import { assignTransition, displacedText, lineupOf, programType, transition } from '../../domain/programState';
import { downloadJson, exportProgram, importProgram, parseExport, type ProgramExport } from '../../db/io';
import { syncConfigured } from '../../sync/config';
import { assignableSpaces, useCanEdit, useSyncStatus, type SpaceInfo } from '../../sync/status';
import { SpacesSheet } from '../components/Spaces';
import { Accordion, BottomSheet, Button, Field, Segmented, inputCls } from '../components/ui';
import type { AssignMode } from '../../sync/runner';
import { run, usePrograms, useProgram } from '../hooks';
import { go } from '../router';
import { isBackupFile } from '../../domain/backup';
import { showToast, withUndo } from '../toast';

const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'program';

/** Programs other than the active ones, grouped by where they stand. Queued and inactive newest first; past by when they ended. */
export interface ProgramGroups {
  next: ProgramEntry[];
  inactive: ProgramEntry[];
  past: ProgramEntry[];
}

export function groupPrograms(entries: ProgramEntry[], activeIds: ReadonlySet<string>): ProgramGroups {
  const by = (status: ProgramEntry['status']) => entries.filter((e) => e.status === status && !activeIds.has(e.program.id));
  const newest = (a: ProgramEntry, b: ProgramEntry) => b.stateAt - a.stateAt || b.program.updatedAt - a.program.updatedAt;
  return {
    next: by('next').sort(newest),
    inactive: by('inactive').sort(newest),
    past: by('ended').sort((a, b) => (b.endedAt ?? 0) - (a.endedAt ?? 0)),
  };
}

/** One group of programs ("up next", "inactive", "past programs"): each folds open to its workouts and its options. */
export function ProgramGroup({ title, entries, names }: { title: string; entries: ProgramEntry[]; names: Map<string, string> }) {
  if (entries.length === 0) return null;
  const meta = (e: ProgramEntry) =>
    e.status === 'ended' && e.endedAt
      ? `ended ${new Date(e.endedAt).toLocaleDateString()}`
      : e.status === 'next'
        ? `after ${names.get(e.after ?? '') ?? 'the current program'}`
        : `${e.program.weeks} weeks`;
  return (
    <Accordion title={title} meta={entries.length} defaultOpen={title !== 'past programs'}>
      <ul className="flex flex-col gap-2" aria-label={title}>
        {entries.map((e) => (
          <li key={e.program.id} className="rounded-2xl border border-line bg-panel px-4 py-1">
            <Accordion title={e.program.name} meta={meta(e)}>
              <PastProgramBody program={e.program} />
            </Accordion>
          </li>
        ))}
      </ul>
    </Accordion>
  );
}

/**
 * Programs deleted in the last 30 days that had training, each with restore. Only people who can
 * edit programs see it (in a client's space, the trainer).
 */
export function RecentlyDeleted() {
  const canEdit = useCanEdit();
  const deleted = useLiveQuery(() => listRecentlyDeleted(), []);
  if (!canEdit || !deleted || deleted.length === 0) return null;
  return (
    <Accordion title="recently deleted" meta={deleted.length} defaultOpen={false}>
      <ul className="flex flex-col gap-2" aria-label="recently deleted">
        {deleted.map((p) => (
          <li key={p.id} className="flex items-center gap-3 rounded-2xl border border-line bg-panel px-4 py-3">
            <span className="min-w-0 flex-1">
              <span className="block truncate font-bold">{p.name}</span>
              <span className="text-sm text-dim">deleted {new Date(p.deletedAt!).toLocaleDateString()}</span>
            </span>
            <Button size="sm" label={`restore ${p.name}`} onClick={() => run(restoreProgram(p.id).then(() => showToast(`“${p.name}” restored`)))}>
              restore
            </Button>
          </li>
        ))}
      </ul>
    </Accordion>
  );
}

function PastProgramBody({ program }: { program: Program }) {
  const full = useProgram(program.id);
  const [open, setOpen] = useState(false);
  if (!full) return null;
  const days = [...full.days].sort((a, b) => a.order - b.order);
  const done = new Set(full.logs.map((l) => l.setPlanId));
  return (
    <div className="flex flex-col gap-2 pb-3">
      <ul className="flex flex-col divide-y divide-line">
        {days.map((d) => {
          const exIds = new Set(full.exercises.filter((e) => e.dayId === d.id).map((e) => e.id));
          const plans = full.plans.filter((p) => exIds.has(p.exerciseId));
          const logged = plans.filter((p) => done.has(p.id)).length;
          return (
            <li key={d.id}>
              <button type="button" className="flex w-full items-center gap-2 py-3 text-left" onClick={() => go({ name: 'editDay', programId: program.id, dayId: d.id })}>
                <span className="min-w-0 flex-1">
                  <span className="block truncate font-bold">{d.name}</span>
                  <span className="text-sm text-dim">
                    {d.type} · {exIds.size} exercise{exIds.size === 1 ? '' : 's'}
                    {plans.length > 0 && ` · ${logged}/${plans.length} sets logged`}
                  </span>
                </span>
                <span className="text-xl text-dim">›</span>
              </button>
            </li>
          );
        })}
      </ul>
      <div className="grid grid-cols-2 gap-2">
        <Button size="sm" onClick={() => go({ name: 'report', programId: program.id })}>
          report
        </Button>
        <Button size="sm" onClick={() => setOpen(true)}>
          options
        </Button>
      </div>
      <ProgramSheet program={open ? program : undefined} onClose={() => setOpen(false)} />
    </div>
  );
}

type NameSheetSpec = { title: string; initial: string; submit: (name: string) => Promise<void> };

/** Everything you can do with one program. */
export function ProgramSheet({ program: s, onClose }: { program: Program | undefined; onClose: () => void }) {
  const canEdit = useCanEdit();
  const entries = usePrograms();
  const sync = useSyncStatus();
  const clients = assignableSpaces(sync);
  const [naming, setNaming] = useState<NameSheetSpec | null>(null);
  const [assigning, setAssigning] = useState(false);
  const entry = entries?.find((e) => e.program.id === s?.id);
  // The active program of this one's type: what "make current" replaces and "queue" follows.
  const current = entries && s ? lineupOf(entries, programType(s))?.current : undefined;
  const isActive = entry !== undefined && entry === current;
  const ended = entry?.status === 'ended';
  const activate = async (id: string) => {
    const moves = displacedText(transition(entries ?? [], { kind: 'makeCurrent', id }).displaced);
    if (moves.length > 0 && !confirm([`make ${s?.name ?? 'it'} current?`, ...moves].join(' '))) return;
    await setActiveProgram(id);
    onClose();
    go({ name: 'today' });
  };
  // A client's space, seen by their trainer: its training also shows on the trainer's overview.
  const clientSpace = sync.space?.role === 'trainer' && !sync.space.personal;
  const remove = async (p: Program) => {
    if (await programHasTraining(p.id)) {
      const where = clientSpace ? "the calendar, progress and your overview of this client" : 'the calendar and progress';
      if (!confirm(`delete ${p.name}? its workouts and logged sets will disappear from ${where}. to keep them, end the program instead.`)) return;
    }
    await withUndo(`“${p.name}” deleted`, () => deleteProgram(p.id));
    onClose();
  };
  return (
    <>
      <BottomSheet open={s !== undefined && !naming && !assigning} onClose={onClose} title={s?.name ?? ''}>
        {s && (
          <>
            {canEdit && ended && (
              <Button variant="primary" size="lg" onClick={() => go({ name: 'next', programId: s.id })}>
                start next program
              </Button>
            )}
            {entry && !ended && !isActive && (
              <Button variant="primary" size="lg" onClick={() => run(activate(s.id))}>
                {entry.status === 'next' ? 'start it now' : 'make current program'}
              </Button>
            )}
            {entry?.status === 'inactive' && current && (
              <Button onClick={() => run(queueNext(s.id).then(onClose))}>queue after {current.program.name}</Button>
            )}
            {entry?.status === 'next' && <Button onClick={() => run(setInactive(s.id).then(onClose))}>take out of the queue</Button>}
            <Button onClick={() => go({ name: 'edit', programId: s.id })}>{ended ? 'details' : canEdit ? 'edit program' : 'view program'}</Button>
            {canEdit && clients.length > 0 && <Button onClick={() => setAssigning(true)}>assign to a client</Button>}
            {canEdit && (
              <Button onClick={() => setNaming({ title: 'duplicate', initial: `${s.name} copy`, submit: async (name) => void (await copyProgram(s.id, { name, isTemplate: false })) })}>
                duplicate
              </Button>
            )}
            {canEdit && (
              <Button onClick={() => setNaming({ title: 'save as template', initial: s.name, submit: async (name) => void (await copyProgram(s.id, { name, isTemplate: true })) })}>
                save as template
              </Button>
            )}
            <Button onClick={() => run(exportProgram(s.id).then((d) => downloadJson(`${slug(s.name)}.liftlog.json`, d)))}>export json</Button>
            {isActive && (
              <Button variant="danger" onClick={() => run(withUndo(`${s.name} ended`, async () => void (await endProgram(s.id))).then(onClose))}>
                end program
              </Button>
            )}
            {canEdit && (
              <Button variant="danger" onClick={() => run(remove(s))}>
                delete
              </Button>
            )}
          </>
        )}
      </BottomSheet>
      {assigning && s && (
        <AssignSheet
          program={s}
          clients={clients}
          onClose={() => {
            setAssigning(false);
            onClose();
          }}
        />
      )}
      {naming && (
        <NameSheet
          key={naming.title}
          spec={naming}
          onClose={() => {
            setNaming(null);
            onClose();
          }}
        />
      )}
    </>
  );
}

/** A trainer sends a copy of this program to clients. Their copy is theirs; this one doesn't change. */
function AssignSheet({ program, clients, onClose }: { program: Program; clients: SpaceInfo[]; onClose: () => void }) {
  const type = programType(program);
  const [name, setName] = useState(program.name);
  const [picked, setPicked] = useState<string[]>(clients.length === 1 ? [clients[0]!.id] : []);
  const [mode, setMode] = useState<AssignMode>('activate');
  const [keepWeights, setKeepWeights] = useState(false);
  const [busy, setBusy] = useState(false);
  // What each client is on now, read from their space (null: couldn't tell, e.g. offline).
  const [theirs, setTheirs] = useState<Record<string, ProgramEntry[] | null>>({});
  const ids = clients.map((c) => c.id).join(',');
  useEffect(() => {
    let live = true;
    for (const id of ids.split(',').filter(Boolean)) {
      void import('../../sync/runner')
        .then((r) => r.clientPrograms(id))
        .then(
          (v) => live && setTheirs((t) => ({ ...t, [id]: v })),
          () => live && setTheirs((t) => ({ ...t, [id]: null })),
        );
    }
    return () => {
      live = false;
    };
  }, [ids, type]);
  const toggle = (id: string) => setPicked((p) => (p.includes(id) ? p.filter((x) => x !== id) : [...p, id]));
  const nameOf = (id: string) => clients.find((c) => c.id === id)?.name ?? 'your client';
  const currentOf = (on: ProgramEntry[] | null | undefined) => (on ? lineupOf(on, type)?.current : undefined);
  // What assigning does in each picked client's space, worked out the way assigning does it.
  const preview: Program = { ...program, id: `assign-preview-${program.id}`, name: name.trim() || program.name };
  const warnings = picked.flatMap((id) => {
    const on = theirs[id];
    const assigned = on ? assignTransition(on, preview, mode) : undefined;
    if (!assigned) return [];
    const who = nameOf(id);
    const { action, result } = assigned;
    const after = result.writes.find((w) => w.programId === preview.id)?.state.after;
    const how =
      action.kind === 'queue'
        ? [`starts when ${who} ends ${on!.find((e) => e.program.id === after)?.program.name ?? 'their current program'}.`]
        : mode === 'next'
          ? [`${who} has no current ${type} program, so it starts now.`]
          : [];
    return [...how, ...displacedText(result.displaced, who)];
  });
  const assign = async () => {
    setBusy(true);
    try {
      const { assignProgram } = await import('../../sync/runner');
      await assignProgram(program.id, picked, { name: name.trim(), keepWeights, mode });
      const who = picked.length === 1 ? nameOf(picked[0]!) : `${picked.length} clients`;
      showToast(`“${name.trim()}” assigned to ${who}`);
      onClose();
    } finally {
      setBusy(false);
    }
  };
  return (
    <BottomSheet open onClose={onClose} title="assign to a client">
      <p className="text-sm text-dim">each client gets their own copy of this {type} program, from week 1 with no logs. this program stays as it is.</p>
      <Field label="name">
        <input className={inputCls} value={name} onChange={(e) => setName(e.target.value)} />
      </Field>
      <fieldset className="flex flex-col gap-2">
        <legend className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">clients</legend>
        {clients.map((c) => {
          const on = theirs[c.id];
          return (
            <label key={c.id} className="flex items-center gap-3 rounded-xl border border-line px-3 py-3">
              <input type="checkbox" className="h-5 w-5" checked={picked.includes(c.id)} onChange={() => toggle(c.id)} />
              <span className="min-w-0">
                <span className="block font-semibold">{c.name}</span>
                <span className="block truncate text-sm text-dim">
                  {on === undefined ? 'checking…' : on === null ? "couldn't check their programs" : currentOf(on) ? `${type}: on ${currentOf(on)!.program.name}` : `no current ${type} program`}
                </span>
              </span>
            </label>
          );
        })}
      </fieldset>
      <Segmented<AssignMode>
        label="for them"
        value={mode}
        onChange={setMode}
        options={[
          { value: 'activate', label: 'make current' },
          { value: 'next', label: 'queue next' },
          { value: 'inactive', label: 'leave inactive' },
        ]}
      />
      {mode === 'inactive' && <p className="text-sm text-dim">it waits under inactive until you or they start it.</p>}
      {warnings.length > 0 && (
        <ul aria-label="what changes for them" className="flex flex-col gap-1 rounded-xl border border-miss/50 p-3 text-sm">
          {warnings.map((w) => (
            <li key={w}>{w}</li>
          ))}
        </ul>
      )}
      <label className="flex items-center gap-3">
        <input type="checkbox" className="h-5 w-5" checked={keepWeights} onChange={(e) => setKeepWeights(e.target.checked)} />
        <span>
          <span className="block font-semibold">keep start weights</span>
          <span className="text-sm text-dim">off: they start with no weights and fill them in as they log.</span>
        </span>
      </label>
      <Button variant="primary" size="lg" disabled={busy || !name.trim() || picked.length === 0} onClick={() => run(assign())}>
        {picked.length > 1 ? `assign to ${picked.length} clients` : 'assign'}
      </Button>
    </BottomSheet>
  );
}

function NameSheet({ spec, onClose }: { spec: NameSheetSpec; onClose: () => void }) {
  const [name, setName] = useState(spec.initial);
  return (
    <BottomSheet open onClose={onClose} title={spec.title}>
      <Field label="name">
        <input className={inputCls} autoFocus value={name} onChange={(e) => setName(e.target.value)} />
      </Field>
      <Button variant="primary" size="lg" disabled={!name.trim()} onClick={() => run(spec.submit(name.trim()).then(onClose))}>
        save
      </Button>
    </BottomSheet>
  );
}

/** New program, import a file, join a trainer. Imports land in past programs until you make one current. */
export function AddProgram({ compact = false }: { compact?: boolean }) {
  const canEdit = useCanEdit();
  const fileRef = useRef<HTMLInputElement>(null);
  const [joining, setJoining] = useState(false);

  const onImport = async (file: File) => {
    let data: ProgramExport;
    if (/\.xlsx$/i.test(file.name)) {
      // Loaded on demand so the spreadsheet reader never weighs down normal app start.
      const [{ readXlsx }, { sheetsToProgram }] = await Promise.all([import('../../import/xlsx'), import('../../import/sheetProgram')]);
      data = sheetsToProgram(readXlsx(new Uint8Array(await file.arrayBuffer())), { name: file.name.replace(/\.xlsx$/i, ''), now: Date.now(), newId });
    } else {
      const raw = JSON.parse(await file.text()) as unknown;
      // A whole backup goes back in from the account screen, merged; not as one program.
      if (isBackupFile(raw)) return showToast("that's a full backup: restore it from account → restore");
      data = parseExport(raw);
    }
    await importProgram(data);
    showToast(`imported “${data.program.name}” into past programs`);
  };

  return (
    <section className="flex flex-col gap-2">
      {canEdit && !compact && (
        <div className="grid grid-cols-2 gap-2">
          <Button onClick={() => go({ name: 'new' })}>+ new program</Button>
          <Button onClick={() => fileRef.current?.click()}>import file</Button>
        </div>
      )}
      {canEdit && compact && <Button onClick={() => fileRef.current?.click()}>import a file</Button>}
      {syncConfigured() && (
        <>
          <Button variant="ghost" onClick={() => setJoining(true)}>
            join a trainer
          </Button>
          <SpacesSheet open={joining} initial="join" onClose={() => setJoining(false)} />
        </>
      )}
      <input
        ref={fileRef}
        type="file"
        accept="application/json,.json,.xlsx"
        className="hidden"
        aria-label="import file"
        onChange={(e) => {
          const f = e.target.files?.[0];
          e.target.value = '';
          if (f) run(onImport(f));
        }}
      />
    </section>
  );
}
