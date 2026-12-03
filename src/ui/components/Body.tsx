import { useLiveQuery } from 'dexie-react-hooks';
import { useEffect, useState } from 'react';
import { dateKey, deleteBodyEntry, listBodyEntries, logBody } from '../../db/account';
import { db } from '../../db/db';
import { undoable } from '../../db/undo';
import { bodyTrend, trendChange, type BodyPoint } from '../../domain/body';
import type { BodyEntry, Unit } from '../../domain/types';
import { fmtNum } from '../format';
import { run, useAccountSettings } from '../hooks';
import { LineChart } from './Chart';
import { BottomSheet, Button, Empty, Field, NumberInput, inputCls } from './ui';

/*
 * Body weight: a weigh-in a day (with body fat % if you track it), and the 7-day average as the
 * trend. It's the person's own, whichever space is showing; a client can share it with a trainer.
 */

const shortDate = (date: string) => new Date(`${date}T12:00:00`).toLocaleDateString([], { month: 'short', day: 'numeric' });
const signed = (n: number) => `${n > 0 ? '+' : n < 0 ? '−' : '±'}${fmtNum(Math.abs(n))}`;

/** Log (or fix) a day's weigh-in. Opens on today, prefilled with what's there. */
export function LogWeightSheet({ open, onClose }: { open: boolean; onClose: () => void }) {
  const settings = useAccountSettings();
  const [date, setDate] = useState(dateKey());
  const existing = useLiveQuery(async () => {
    const e = await db.bodyEntries.get(`w-${date}`);
    return e && e.deletedAt === undefined ? e : null;
  }, [date]);
  const [weight, setWeight] = useState<number | undefined>();
  const [bodyFat, setBodyFat] = useState<number | undefined>();
  const [unit, setUnit] = useState<Unit | undefined>();
  // Prefill from that day's entry when the day changes (or the sheet opens).
  useEffect(() => {
    if (existing === undefined) return;
    setWeight(existing?.weight);
    setBodyFat(existing?.bodyFat);
    setUnit(existing?.unit);
  }, [existing, open]);
  useEffect(() => {
    if (open) setDate(dateKey());
  }, [open]);
  if (!settings) return null;
  const u = unit ?? settings.unit;
  const ok =
    (weight === undefined || (weight >= 1 && weight <= 1500)) && (bodyFat === undefined || (bodyFat >= 1 && bodyFat <= 80)) && (weight !== undefined || bodyFat !== undefined);
  const save = async () => {
    await logBody({ date, weight, bodyFat, unit: u });
    onClose();
  };
  return (
    <BottomSheet open={open} onClose={onClose} title="log weight">
      <Field label="day">
        <input type="date" className={inputCls} max={dateKey()} value={date} onChange={(e) => e.target.value && setDate(e.target.value)} />
      </Field>
      <Field label={`weight (${u})`}>
        <NumberInput label="weight" className="h-14 text-2xl" value={weight} onChange={setWeight} />
      </Field>
      <Field label="body fat % (optional)">
        <NumberInput label="body fat" className="h-12 text-lg" placeholder="—" value={bodyFat} onChange={setBodyFat} />
      </Field>
      {existing && <p className="text-sm text-dim">replaces what you logged for {shortDate(date)}.</p>}
      <Button variant="primary" size="lg" disabled={!ok} onClick={() => run(save())}>
        save
      </Button>
    </BottomSheet>
  );
}

/** "log weight", for the workout tab. */
export function QuickLogWeight() {
  const [open, setOpen] = useState(false);
  return (
    <>
      <Button size="sm" variant="ghost" onClick={() => setOpen(true)}>
        + log weight
      </Button>
      <LogWeightSheet open={open} onClose={() => setOpen(false)} />
    </>
  );
}

/** The trend: latest weigh-in, the 7-day average and how it moved, a chart of the average, recent entries. */
export function BodyWeight({ entries, unit, mine }: { entries: BodyEntry[]; unit: Unit; mine: boolean }) {
  const [logging, setLogging] = useState(false);
  const pts = bodyTrend(entries, unit);
  const weighed = pts.filter((p): p is BodyPoint & { weight: number; average: number } => p.weight !== undefined && p.average !== undefined);
  const last = weighed[weighed.length - 1];
  const change = trendChange(pts, 30);
  const fat = [...pts].reverse().find((p) => p.bodyFat !== undefined);
  const recent = [...entries].sort((a, b) => b.date.localeCompare(a.date)).slice(0, 7);
  return (
    <section aria-label="body weight" className="flex flex-col gap-3">
      <div className="flex items-center gap-2">
        <h2 className="flex-1 text-lg font-bold">body weight</h2>
        {mine && (
          <Button size="sm" onClick={() => setLogging(true)}>
            + log
          </Button>
        )}
      </div>
      {!last && !fat ? (
        <Empty>{mine ? 'log your weight and the trend shows up here.' : 'nothing logged yet.'}</Empty>
      ) : (
        <>
          <div className="grid grid-cols-3 gap-2">
            <Stat label="latest" value={last ? `${fmtNum(last.weight)} ${unit}` : '—'} sub={last ? shortDate(last.date) : ''} />
            <Stat label="7-day avg" value={last ? `${fmtNum(last.average)}` : '—'} sub={change === undefined ? '' : `${signed(change)} in 30 days`} />
            <Stat label="body fat" value={fat?.bodyFat !== undefined ? `${fmtNum(fat.bodyFat)}%` : '—'} sub={fat ? shortDate(fat.date) : ''} />
          </div>
          {weighed.length > 1 && (
            <div className="rounded-2xl border border-line bg-panel p-4">
              <LineChart
                label={`body weight, 7-day average, in ${unit}`}
                format={(v) => `${fmtNum(Math.round(v * 10) / 10)} ${unit}`}
                points={weighed.map((p) => ({
                  x: p.at,
                  y: p.average,
                  label: (
                    <>
                      <span className="text-ink">{shortDate(p.date)}</span>
                      <span className="font-semibold text-ink">
                        avg {fmtNum(p.average)} {unit}
                      </span>
                      <span>weighed {fmtNum(p.weight)}</span>
                    </>
                  ),
                }))}
              />
            </div>
          )}
          <ul aria-label="recent weigh-ins" className="divide-y divide-line rounded-2xl border border-line bg-panel">
            {recent.map((e) => (
              <li key={e.id} className="flex items-center gap-3 px-3 py-2">
                <span className="w-16 text-sm text-dim">{shortDate(e.date)}</span>
                <span className="flex-1 font-semibold tabular-nums">
                  {e.weight !== undefined ? `${fmtNum(e.weight)} ${e.unit}` : '—'}
                  {e.bodyFat !== undefined && <span className="font-normal text-dim"> · {fmtNum(e.bodyFat)}%</span>}
                </span>
                {mine && (
                  <Button
                    size="sm"
                    variant="ghost"
                    label={`delete ${shortDate(e.date)}`}
                    onClick={() => run(undoable(`weigh-in for ${shortDate(e.date)} deleted`, () => deleteBodyEntry(e.id)))}
                  >
                    ✕
                  </Button>
                )}
              </li>
            ))}
          </ul>
        </>
      )}
      {mine && <LogWeightSheet open={logging} onClose={() => setLogging(false)} />}
    </section>
  );
}

function Stat({ label, value, sub }: { label: string; value: string; sub: string }) {
  return (
    <div className="rounded-2xl border border-line bg-panel p-3">
      <div className="text-xs font-semibold uppercase tracking-wide text-dim">{label}</div>
      <div className="mt-1 truncate text-xl font-bold tabular-nums">{value}</div>
      <div className="truncate text-xs text-dim">{sub}</div>
    </div>
  );
}

/** This account's own body weight. */
export function MyBodyWeight() {
  const entries = useLiveQuery(listBodyEntries, []);
  const settings = useAccountSettings();
  if (!entries || !settings) return null;
  return <BodyWeight entries={entries} unit={settings.unit} mine />;
}

/** On a client's space, for their trainer: the client's body weight if they share it. */
export function ClientBodyWeight({ name }: { name: string }) {
  const settings = useAccountSettings();
  const [entries, setEntries] = useState<BodyEntry[] | null | undefined>(undefined);
  useEffect(() => {
    let live = true;
    void import('../../sync/runner')
      .then((r) => r.clientBodyEntries())
      .then(
        (e) => live && setEntries(e),
        () => live && setEntries(null),
      );
    return () => {
      live = false;
    };
  }, []);
  if (!settings || entries === undefined) return null;
  if (entries === null) return <Empty>couldn't load {name}'s body weight. check your connection.</Empty>;
  if (entries.length === 0) {
    return (
      <section aria-label="body weight" className="flex flex-col gap-2">
        <h2 className="text-lg font-bold">body weight</h2>
        <Empty>{name} doesn't share their body weight with you, or hasn't logged any. they can turn sharing on in their account tab.</Empty>
      </section>
    );
  }
  return <BodyWeight entries={entries} unit={settings.unit} mine={false} />;
}
