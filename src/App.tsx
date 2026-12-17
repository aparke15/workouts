import { lazy, Suspense } from 'react';
import { RestTimerBar } from './ui/restTimer';
import { TabBar, Toaster } from './ui/components/ui';
import { useRoute } from './ui/router';
import { DayEditor } from './ui/screens/DayEditor';
import { ExerciseDetail } from './ui/screens/ExerciseDetail';
import { Logger } from './ui/screens/Logger';
import { ProgramEditor } from './ui/screens/ProgramEditor';
import { NextProgram } from './ui/screens/NextProgram';
import { NewProgram } from './ui/screens/NewProgram';
import { StartWeights } from './ui/screens/StartWeights';
import { WorkoutTemplatesScreen } from './ui/screens/WorkoutTemplates';
import { ProgramReport } from './ui/screens/ProgramResults';
import { CalendarScreen } from './ui/screens/Calendar';
import { EditWorkout } from './ui/screens/EditWorkout';
import { useSyncStatus } from './sync/status';
import { Today } from './ui/screens/Today';
import { TimersScreen } from './ui/screens/Timers';
import { useTheme } from './ui/theme';
import { HistoryDock } from './ui/history';
import { SpaceLoading } from './ui/components/SpaceLoading';
import { useSpaceLoading } from './ui/hooks';
import type { Route } from './ui/router';

// The service worker precaches both progress views for offline use.
const ProgressScreen = lazy(() => import('./ui/screens/Progress').then(m => ({ default: m.ProgressScreen })));
const ExerciseProgress = lazy(() => import('./ui/screens/Progress').then(m => ({ default: m.ExerciseProgress })));

// Loaded on demand: they bring in the Supabase client.
const AccountScreen = lazy(() => import('./ui/screens/Sync'));
const Welcome = lazy(() => import('./ui/screens/Welcome'));
const ChooseAccount = lazy(() => import('./ui/screens/ChooseAccount'));
const ClientsScreen = lazy(() => import('./ui/screens/Clients'));

export function App() {
  useTheme();
  const status = useSyncStatus();
  // Builds with sync need an account. Until the stored session has been read, show nothing
  // rather than flash the sign-in page.
  if (status.phase === 'starting') return null;
  if (status.phase === 'signed-out') {
    return (
      <Suspense fallback={null}>
        <Welcome />
        <Toaster />
      </Suspense>
    );
  }
  if (status.email && status.accountType === null) {
    return (
      <Suspense fallback={null}>
        <ChooseAccount />
        <Toaster />
      </Suspense>
    );
  }
  return <Main />;
}

/** Screens that don't show the shown space's records: they stay usable while it loads. */
const APART_FROM_SPACE = new Set<Route['name']>(['account', 'timer', 'clients']);

function Main() {
  const r = useRoute();
  const loading = useSpaceLoading();
  let screen;
  switch (r.name) {
    case 'today':
      screen = <Today programId={r.programId} week={r.week} dayId={r.dayId} />;
      break;
    case 'log':
      screen = <Logger exerciseId={r.exerciseId} week={r.week} />;
      break;
    case 'edit':
      screen = <ProgramEditor programId={r.programId} />;
      break;
    case 'editDay':
      screen = <DayEditor programId={r.programId} dayId={r.dayId} />;
      break;
    case 'editExercise':
      screen = <ExerciseDetail programId={r.programId} exerciseId={r.exerciseId} />;
      break;
    case 'next':
      screen = <NextProgram finishedId={r.programId} />;
      break;
    case 'new':
      screen = <NewProgram templateId={r.templateId} programName={r.programName} />;
      break;
    case 'startWeights':
      screen = <StartWeights templateId={r.templateId} programName={r.programName} />;
      break;
    case 'workoutTemplates':
      screen = <WorkoutTemplatesScreen />;
      break;
    case 'report':
      screen = <ProgramReport programId={r.programId} />;
      break;
    case 'progress':
      screen = <Suspense fallback={null}><ProgressScreen /></Suspense>;
      break;
    case 'exercise':
      screen = <Suspense fallback={null}><ExerciseProgress exerciseKey={r.key} /></Suspense>;
      break;
    case 'calendar':
      screen = <CalendarScreen />;
      break;
    case 'workout':
      screen = <EditWorkout id={r.id} />;
      break;
    case 'timer':
      screen = <TimersScreen />;
      break;
    case 'clients':
      screen = (
        <Suspense fallback={null}>
          <ClientsScreen />
        </Suspense>
      );
      break;
    case 'account':
      screen = (
        <Suspense fallback={null}>
          <AccountScreen />
        </Suspense>
      );
      break;
  }
  // Until the shown space has fully loaded, nothing of it shows (and nothing in it can change).
  if (loading && !APART_FROM_SPACE.has(r.name)) screen = <SpaceLoading />;
  return (
    <div className="mx-auto min-h-dvh max-w-md pb-44">
      {screen}
      {!loading && <HistoryDock />}
      <RestTimerBar />
      <Toaster />
      <TabBar />
    </div>
  );
}
