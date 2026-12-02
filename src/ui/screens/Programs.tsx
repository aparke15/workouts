import { useLiveQuery } from 'dexie-react-hooks';
import { useRef, useState } from 'react';
import type { Program } from '../../domain/types';
import { db, newId } from '../../db/db';
import { copyProgram, deleteProgram, endProgram, setActiveProgram } from '../../db/repo';
import { downloadJson, exportProgram, importProgram, parseExport, type ProgramExport } from '../../db/io';
import { undoable } from '../../db/undo';
import { syncConfigured } from '../../sync/config';
import { useCanEdit } from '../../sync/status';
import { SpacesSheet } from '../components/Spaces';
import { Accordion, BottomSheet, Button, Field, inputCls } from '../components/ui';
import { run, useActiveProgramId, useProgram } from '../hooks';
import { go } from '../router';
import { showToast } from '../toast';

const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'program';

/** Programs in this space other than the active one (finished, or set aside), newest first. */
export function usePastPrograms(activeId: string | null | undefined): Program[] | undefined {
  return useLiveQuery(
    async () => (await db.programs.toArray()).filter((p) => p.deletedAt === undefined && !p.isTemplate && !p.draft && p.id !== activeId).sort((a, b) => (b.endedAt ?? b.updatedAt) - (a.endedAt ?? a.updatedAt)),
    [activeId],
  );
}

/** "past programs": each one folds open to its workouts and its options. */
export function PastPrograms({ programs }: { programs: Program[] }) {
  if (programs.length === 0) return null;
  return (
    <Accordion title="past programs" meta={programs.length}>
      <ul className="flex flex-col gap-2">
        {programs.map((p) => (
          <li key={p.id} className="rounded-2xl border border-line bg-panel px-4 py-1">
            <Accordion title={p.name} meta={p.endedAt !== undefined ? `ended ${new Date(p.endedAt).toLocaleDateString()}` : 'not active'}>
              <PastProgramBody program={p} />
            </Accordion>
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
  const activeId = useActiveProgramId();
  const [naming, setNaming] = useState<NameSheetSpec | null>(null);
  const isActive = s !== undefined && s.id === activeId;
  return (
    <>
      <BottomSheet open={s !== undefined && !naming} onClose={onClose} title={s?.name ?? ''}>
        {s && (
          <>
            {canEdit && s.endedAt !== undefined && (
              <Button variant="primary" size="lg" onClick={() => go({ name: 'next', programId: s.id })}>
                start next program
              </Button>
            )}
            {s.endedAt === undefined && !isActive && (
              <Button variant="primary" size="lg" onClick={() => run(setActiveProgram(s.id).then(() => (onClose(), go({ name: 'today' }))))}>
                make current program
              </Button>
            )}
            <Button onClick={() => go({ name: 'edit', programId: s.id })}>{s.endedAt !== undefined ? 'details' : canEdit ? 'edit program' : 'view program'}</Button>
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
            {canEdit && isActive && s.endedAt === undefined && (
              <Button variant="danger" onClick={() => run(undoable(`${s.name} ended`, () => endProgram(s.id)).then(onClose))}>
                end program
              </Button>
            )}
            {canEdit && (
              <Button variant="danger" onClick={() => run(undoable(`“${s.name}” deleted`, () => deleteProgram(s.id)).then(onClose))}>
                delete
              </Button>
            )}
          </>
        )}
      </BottomSheet>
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
      data = parseExport(JSON.parse(await file.text()) as unknown);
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
