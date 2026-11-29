import { useState } from 'react';
import type { DayType } from '../../domain/types';
import { addDay, addWeek, endProgram, removeLastWeek, reopenProgram, reorder, updateProgram } from '../../db/repo';
import { undoable } from '../../db/undo';
import { useCanEdit } from '../../sync/status';
import { BottomSheet, Button, Empty, Field, Header, ReorderList, Segmented, inputCls } from '../components/ui';
import { run, useActiveProgramId, useProgram } from '../hooks';
import { go } from '../router';
import { ProgramResults } from './ProgramResults';

export function ProgramEditor({ programId }: { programId?: string }) {
  const activeId = useActiveProgramId();
  const id = programId ?? activeId;
  const full = useProgram(id);
  const [adding, setAdding] = useState(false);
  const canEdit = useCanEdit();
  if (full === undefined || activeId === undefined) return null;
  if (!full) {
    return (
      <>
        <Header title="program" />
        <div className="p-4">
          <Empty>
            no program selected.
            <div className="mt-4">
              <Button variant="primary" onClick={() => go({ name: 'programs' })}>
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
        <Header title={p.name} sub={`ended ${new Date(p.endedAt).toLocaleDateString()}`} back={programId ? { name: 'programs' } : undefined} />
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
      <Header title={p.name} sub={p.isTemplate ? 'template' : p.id === activeId ? 'active program' : 'program'} back={programId ? { name: 'programs' } : undefined} />
      <main className="flex flex-col gap-5 p-4">
        {canEdit && <Field label="name">
          <input key={p.id} className={inputCls} defaultValue={p.name} onBlur={(e) => e.target.value.trim() && e.target.value !== p.name && run(updateProgram(p.id, { name: e.target.value.trim() }))} />
        </Field>}

        <section>
          <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">weeks</div>
          <div className="flex items-center gap-3">
            {canEdit && <Button label="remove last week" disabled={p.weeks <= 1} onClick={() => run(undoable(`week ${p.weeks} removed`, () => removeLastWeek(p.id)))}>
              − week
            </Button>}
            <div className="flex-1 text-center text-2xl font-bold">
              {p.weeks} weeks
              {!p.isTemplate && <div className="text-sm font-normal text-dim">on week {full.currentWeek}</div>}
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
                      {d.type} · {count} exercise{count === 1 ? '' : 's'}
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

        {!p.isTemplate && <Button onClick={() => go({ name: 'report', programId: p.id })}>report</Button>}
        {canEdit && !p.isTemplate && (
          <Button variant="danger" onClick={() => run(undoable(`${p.name} ended`, () => endProgram(p.id)))}>
            end program
          </Button>
        )}
      </main>
      <AddDaySheet open={adding} onClose={() => setAdding(false)} programId={p.id} />
    </>
  );
}

function AddDaySheet({ open, onClose, programId }: { open: boolean; onClose: () => void; programId: string }) {
  const [name, setName] = useState('');
  const [type, setType] = useState<DayType>('strength');
  return (
    <BottomSheet open={open} onClose={onClose} title="add day">
      <Field label="name">
        <input className={inputCls} value={name} autoFocus onChange={(e) => setName(e.target.value)} placeholder="e.g. strength d" />
      </Field>
      <Segmented<DayType>
        label="type"
        value={type}
        onChange={setType}
        options={[
          { value: 'strength', label: 'strength' },
          { value: 'cardio', label: 'cardio' },
        ]}
      />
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
