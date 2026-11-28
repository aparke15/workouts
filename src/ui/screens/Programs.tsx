import { useLiveQuery } from 'dexie-react-hooks';
import { useRef, useState } from 'react';
import type { Program } from '../../domain/types';
import { db, newId } from '../../db/db';
import { copyProgram, createProgram, deleteProgram, setActiveProgram } from '../../db/repo';
import { downloadJson, exportProgram, importProgram, parseExport, type ProgramExport } from '../../db/io';
import { undoable } from '../../db/undo';
import { SyncBadge } from '../components/SyncBadge';
import { BottomSheet, Button, Empty, Field, Header, NumberInput, inputCls } from '../components/ui';
import { cx } from '../format';
import { run, useActiveProgramId } from '../hooks';
import { go } from '../router';
import { showToast } from '../toast';

type Sheet =
  | { kind: 'actions'; program: Program }
  | { kind: 'name'; title: string; initial: string; weeks?: boolean; submit: (name: string, weeks: number) => Promise<void> }
  | null;

const slug = (s: string) => s.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'program';

export function Programs() {
  const activeId = useActiveProgramId();
  const programs = useLiveQuery(async () => (await db.programs.toArray()).filter((p) => p.deletedAt === undefined).sort((a, b) => b.updatedAt - a.updatedAt), []);
  const [sheet, setSheet] = useState<Sheet>(null);
  const fileRef = useRef<HTMLInputElement>(null);
  if (!programs) return null;
  const close = () => setSheet(null);
  const list = programs.filter((p) => !p.isTemplate && p.endedAt === undefined);
  const finished = programs.filter((p) => !p.isTemplate && p.endedAt !== undefined);
  const templates = programs.filter((p) => p.isTemplate);

  const onImport = async (file: File) => {
    let data: ProgramExport;
    if (/\.xlsx$/i.test(file.name)) {
      // Loaded on demand so the spreadsheet reader never weighs down normal app start.
      const [{ readXlsx }, { sheetsToProgram }] = await Promise.all([import('../../import/xlsx'), import('../../import/sheetProgram')]);
      data = sheetsToProgram(readXlsx(new Uint8Array(await file.arrayBuffer())), { name: file.name.replace(/\.xlsx$/i, ''), now: Date.now(), newId });
    } else {
      data = parseExport(JSON.parse(await file.text()) as unknown);
    }
    const id = await importProgram(data);
    if (!activeId && !data.program.isTemplate) await setActiveProgram(id);
    showToast(`imported “${data.program.name}”`);
  };

  const row = (p: Program) => (
    <li key={p.id}>
      <button type="button" onClick={() => setSheet({ kind: 'actions', program: p })} className={cx('flex w-full items-center gap-3 rounded-2xl border bg-panel p-4 text-left active:bg-raised', p.id === activeId ? 'border-hit' : 'border-line')}>
        <span className="min-w-0 flex-1">
          <span className="block truncate text-lg font-bold">{p.name}</span>
          <span className="text-sm text-dim">
            {p.weeks} weeks
            {p.endedAt !== undefined && ` · ended ${new Date(p.endedAt).toLocaleDateString()}`}
            {p.id === activeId && <span className="font-semibold text-hit"> · active</span>}
          </span>
        </span>
        <span className="text-2xl text-dim">⋯</span>
      </button>
    </li>
  );

  const s = sheet?.kind === 'actions' ? sheet.program : undefined;

  return (
    <>
      <Header title="programs" right={<SyncBadge />} />
      <main className="flex flex-col gap-5 p-4">
        <section>
          <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">programs</div>
          {list.length === 0 ? <Empty>no programs yet. start one from a template.</Empty> : <ul className="flex flex-col gap-2">{list.map(row)}</ul>}
        </section>
        {finished.length > 0 && (
          <section>
            <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">finished</div>
            <ul className="flex flex-col gap-2">{finished.map(row)}</ul>
          </section>
        )}
        <section>
          <div className="mb-2 text-sm font-semibold uppercase tracking-wide text-dim">templates</div>
          {templates.length === 0 ? <Empty>no templates.</Empty> : <ul className="flex flex-col gap-2">{templates.map(row)}</ul>}
        </section>
        <div className="grid grid-cols-2 gap-2">
          <Button
            onClick={() =>
              setSheet({
                kind: 'name',
                title: 'new blank program',
                initial: '',
                weeks: true,
                submit: async (name, weeks) => {
                  const id = await createProgram({ name, weeks, isTemplate: false });
                  if (!activeId) await setActiveProgram(id);
                  go({ name: 'edit', programId: id });
                },
              })
            }
          >
            + new program
          </Button>
          <Button onClick={() => fileRef.current?.click()}>import file</Button>
        </div>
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
      </main>

      <BottomSheet open={s !== undefined} onClose={close} title={s?.name ?? ''}>
        {s?.endedAt !== undefined && s && (
          <Button variant="primary" size="lg" onClick={() => go({ name: 'next', programId: s.id })}>
            start next program
          </Button>
        )}
        {s && !s.isTemplate && s.endedAt === undefined && s.id !== activeId && (
          <Button variant="primary" size="lg" onClick={() => run(setActiveProgram(s.id).then(() => go({ name: 'today' })))}>
            make active
          </Button>
        )}
        {s?.isTemplate && (
          <Button
            variant="primary"
            size="lg"
            onClick={() =>
              setSheet({
                kind: 'name',
                title: 'new program from template',
                initial: s.name,
                submit: async (name) => {
                  const id = await copyProgram(s.id, { name, isTemplate: false });
                  await setActiveProgram(id);
                  go({ name: 'today' });
                },
              })
            }
          >
            new program from template
          </Button>
        )}
        {s && (
          <>
            <Button onClick={() => go({ name: 'edit', programId: s.id })}>{s.endedAt !== undefined ? 'results' : 'edit'}</Button>
            <Button onClick={() => setSheet({ kind: 'name', title: 'duplicate', initial: `${s.name} copy`, submit: async (name) => void (await copyProgram(s.id, { name, isTemplate: s.isTemplate })) })}>
              duplicate
            </Button>
            {!s.isTemplate && (
              <Button onClick={() => setSheet({ kind: 'name', title: 'save as template', initial: s.name, submit: async (name) => void (await copyProgram(s.id, { name, isTemplate: true })) })}>
                save as template
              </Button>
            )}
            <Button onClick={() => run(exportProgram(s.id).then((d) => downloadJson(`${slug(s.name)}.liftlog.json`, d)))}>export json</Button>
            <Button variant="danger" onClick={() => run(undoable(`“${s.name}” deleted`, () => deleteProgram(s.id)).then(close))}>
              delete
            </Button>
          </>
        )}
      </BottomSheet>

      {sheet?.kind === 'name' && <NameSheet key={sheet.title} sheet={sheet} onClose={close} />}
    </>
  );
}

function NameSheet({ sheet, onClose }: { sheet: Extract<Sheet, { kind: 'name' }>; onClose: () => void }) {
  const [name, setName] = useState(sheet.initial);
  const [weeks, setWeeks] = useState<number | undefined>(6);
  return (
    <BottomSheet open onClose={onClose} title={sheet.title}>
      <Field label="name">
        <input className={inputCls} autoFocus value={name} onChange={(e) => setName(e.target.value)} />
      </Field>
      {sheet.weeks && (
        <Field label="weeks">
          <NumberInput label="weeks" className="h-12 text-lg" value={weeks} onChange={setWeeks} />
        </Field>
      )}
      <Button
        variant="primary"
        size="lg"
        disabled={!name.trim() || (sheet.weeks === true && !(weeks && weeks >= 1))}
        onClick={() => run(sheet.submit(name.trim(), Math.round(weeks ?? 6)).then(onClose))}
      >
        save
      </Button>
    </BottomSheet>
  );
}
