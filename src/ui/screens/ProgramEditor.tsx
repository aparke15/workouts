import { useState } from 'react';
import { PROGRAM_TYPES, dayTypeLabel, displacedText, entriesOf, programType, transition } from '../../domain/programState';
import type { DayType, Program, ProgramType } from '../../domain/types';
import { activeOf, addDay, addWeek, deleteProgram, endProgram, finishDraft, removeLastWeek, reopenProgram, reorder, setProgramType, updateProgram, type ProgramEntry } from '../../db/repo';
import { useCanEdit } from '../../sync/status';
import { BottomSheet, Button, Empty, Field, Header, ReorderList, Segmented, inputCls } from '../components/ui';
import { run, useActiveProgramId, usePrograms, useProgram } from '../hooks';
import { go } from '../router';
import { showToast, withUndo } from '../toast';
import { ProgramResults } from './ProgramResults';
import { HistoryButton, HistorySheet } from '../history';

export function ProgramEditor({ programId }: { programId?: string }) {
  const activeId = useActiveProgramId();
  const id = programId ?? activeId;
  const full = useProgram(id);
  const entries = usePrograms();
  const [adding, setAdding] = useState(false);
  const [history, setHistory] = useState(false);
  const canEdit = useCanEdit();
  if (full === undefined || activeId === undefined || entries === undefined) return null;
  if (!full) {
    return (
      <>
        <Header title="program" />
        <div className="p-4">
          <Empty>
            no program selected.
            <div className="mt-4">
              <Button variant="primary" onClick={() => go({ name: 'today' })}>
                programs
              </Button>
            </div>
          </Empty>
        </div>
      </>
    );
  }
  const p = full.program;
  const days = [...full.days].sort((a, b) => a.order - b.order);

  if (p.endedAt !== undefined) {
    return (
      <>
        <Header title={p.name} sub={`ended ${new Date(p.endedAt).toLocaleDateString()}`} back={programId ? { name: 'today' } : undefined} />
        <main className="flex flex-col gap-5 p-4">
          {canEdit && (
            <Button variant="primary" size="lg" onClick={() => go({ name: 'next', programId: p.id })}>
              start next program
            </Button>
          )}
          <ProgramResults full={full} />
          {canEdit && (
            <Button variant="ghost" onClick={() => run(reopenProgram(p.id))}>
              reopen program
            </Button>
          )}
        </main>
      </>
    );
  }

  return (
    <>
      <Header
        title={p.name}
        sub={
          p.draft
            ? `new ${programType(p)} program · not created yet`
            : p.isTemplate
              ? `${programType(p)} template`
              : activeOf(entries).some((e) => e.program.id === p.id)
                ? `active ${programType(p)} program`
                : `${programType(p)} program`
        }
        back={p.draft ? { name: 'new' } : programId ? { name: 'today' } : undefined}
        right={<HistoryButton onClick={() => setHistory(true)} />}
      />
      <HistorySheet open={history} onClose={() => setHistory(false)} />
      <main className="flex flex-col gap-5 p-4">
        {canEdit && <Field label="name">
          <input key={p.id} className={inputCls} defaultValue={p.name} onBlur={(e) => e.target.value.trim() && e.target.value !== p.name && run(updateProgram(p.id, { name: e.target.value.trim() }))} />
        </Field>}
        {canEdit && <TypePicker program={p} entries={entries} />}

        <section>
          <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">weeks</div>
          <div className="flex items-center gap-3">
            {canEdit && <Button label="remove last week" disabled={p.weeks <= 1} onClick={() => run(withUndo(`week ${p.weeks} removed`, () => removeLastWeek(p.id)))}>
              − week
            </Button>}
            <div className="flex-1 text-center text-2xl font-bold">
              {p.weeks} weeks
              {!p.isTemplate && !p.draft && <div className="text-sm font-normal text-dim">on week {full.currentWeek}</div>}
            </div>
            {canEdit && (
              <Button label="add week" onClick={() => run(addWeek(p.id))}>
                + week
              </Button>
            )}
          </div>
        </section>

        <section>
          <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">days</div>
          <ReorderList
            items={days}
            locked={!canEdit}
            onReorder={(ids) => run(reorder('days', ids))}
            render={(d) => {
              const count = full.exercises.filter((e) => e.dayId === d.id && !e.replacedById).length;
              return (
                <button type="button" className="flex w-full items-center gap-2 py-4 pr-4 text-left" onClick={() => go({ name: 'editDay', programId: p.id, dayId: d.id })}>
                  <span className="flex-1">
                    <span className="block text-lg font-bold">{d.name}</span>
                    <span className="text-sm text-dim">
                      {dayTypeLabel(p, d)} · {count} exercise{count === 1 ? '' : 's'}
                    </span>
                  </span>
                  <span className="text-2xl text-dim">›</span>
                </button>
              );
            }}
          />
          {canEdit && (
            <Button className="mt-3 w-full" onClick={() => setAdding(true)}>
              + add day
            </Button>
          )}
        </section>

        {!canEdit && p.notes && <p className="whitespace-pre-wrap text-dim">{p.notes}</p>}
        {canEdit && <Field label="notes">
          <textarea key={p.id} rows={3} className={`${inputCls} h-auto py-2`} defaultValue={p.notes} onBlur={(e) => e.target.value !== p.notes && run(updateProgram(p.id, { notes: e.target.value }))} />
        </Field>}

        {p.draft ? (
          canEdit && <CreateDraft program={p} entries={entries} />
        ) : (
          !p.isTemplate && <Button onClick={() => go({ name: 'report', programId: p.id })}>report</Button>
        )}
        {canEdit && !p.isTemplate && !p.draft && (
          <Button variant="danger" onClick={() => run(withUndo(`${p.name} ended`, async () => void (await endProgram(p.id))))}>
            end program
          </Button>
        )}
      </main>
      <AddDaySheet open={adding} onClose={() => setAdding(false)} programId={p.id} mobility={programType(p) === 'mobility'} />
    </>
  );
}

/**
 * What a program trains. One program of each type is active at a time, so changing an active
 * program's type replaces the active one of the new type (after asking).
 */
function TypePicker({ program, entries }: { program: Program; entries: ProgramEntry[] }) {
  const change = async (type: ProgramType) => {
    const moves = displacedText(transition(entries, { kind: 'changeType', id: program.id, type }).displaced);
    if (moves.length > 0 && !confirm([`${program.name} stays current as a ${type} program.`, ...moves].join(' '))) return;
    await setProgramType(program.id, type);
  };
  return (
    <Segmented<ProgramType> label="type" value={programType(program)} onChange={(t) => run(change(t))} options={PROGRAM_TYPES.map((t) => ({ value: t, label: t }))} />
  );
}

/** The end of setting up a new program: create it, and choose whether the workout tab follows it. */
function CreateDraft({ program, entries }: { program: Program; entries: ProgramEntry[] }) {
  const programId = program.id;
  const name = program.name;
  const type = programType(program);
  const [makeActive, setMakeActive] = useState(true);
  // A draft isn't among the space's programs yet: work it out as one that's about to be.
  const moves = displacedText(transition([...entries, ...entriesOf([{ ...program, draft: undefined }], [])], { kind: 'makeCurrent', id: programId }).displaced);
  const create = async () => {
    await finishDraft(programId, makeActive);
    showToast(makeActive ? `“${name}” created` : `“${name}” created. it's under inactive until you make it current.`);
    go({ name: 'today' }, true);
  };
  return (
    <section aria-label="create program" className="flex flex-col gap-3 rounded-2xl border border-line bg-panel p-4">
      <label className="flex items-center gap-3">
        <input type="checkbox" className="h-5 w-5" checked={makeActive} onChange={(e) => setMakeActive(e.target.checked)} />
        <span>
          <span className="block font-semibold">make it my active {type} program</span>
          <span className="text-sm text-dim">
            {moves.length > 0 ? moves.join(' ') : 'the workout tab follows it, alongside any other types.'}
          </span>
        </span>
      </label>
      <Button variant="primary" size="lg" onClick={() => run(create())}>
        create program
      </Button>
      <Button
        variant="ghost"
        onClick={() =>
          run(
            withUndo(`“${name}” discarded`, () => deleteProgram(programId)).then(() => go({ name: 'new' }, true)),
          )
        }
      >
        discard
      </Button>
    </section>
  );
}

function AddDaySheet({ open, onClose, programId, mobility }: { open: boolean; onClose: () => void; programId: string; mobility: boolean }) {
  const [name, setName] = useState('');
  const [type, setType] = useState<DayType>('strength');
  return (
    <BottomSheet open={open} onClose={onClose} title="add day">
      <Field label="name">
        <input className={inputCls} value={name} autoFocus onChange={(e) => setName(e.target.value)} placeholder="e.g. strength d" />
      </Field>
      {!mobility && (
        <Segmented<DayType>
          label="type"
          value={type}
          onChange={setType}
          options={[
            { value: 'strength', label: 'strength' },
            { value: 'cardio', label: 'cardio' },
          ]}
        />
      )}
      <Button
        variant="primary"
        size="lg"
        disabled={!name.trim()}
        onClick={() =>
          run(
            addDay(programId, name.trim(), type).then(() => {
              setName('');
              onClose();
            }),
          )
        }
      >
        add day
      </Button>
    </BottomSheet>
  );
}
