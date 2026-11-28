import { lazy, Suspense } from 'react';
import { RestTimerBar } from './ui/restTimer';
import { TabBar, Toaster } from './ui/components/ui';
import { useRoute } from './ui/router';
import { DayEditor } from './ui/screens/DayEditor';
import { ExerciseDetail } from './ui/screens/ExerciseDetail';
import { Logger } from './ui/screens/Logger';
import { ProgramEditor } from './ui/screens/ProgramEditor';
import { NextProgram } from './ui/screens/NextProgram';
import { Programs } from './ui/screens/Programs';
import { Today } from './ui/screens/Today';

// Loaded on demand: it brings in the Supabase client.
const SyncScreen = lazy(() => import('./ui/screens/Sync'));

export function App() {
  const r = useRoute();
  let screen;
  switch (r.name) {
    case 'today':
      screen = <Today week={r.week} dayId={r.dayId} />;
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
    case 'programs':
      screen = <Programs />;
      break;
    case 'next':
      screen = <NextProgram finishedId={r.programId} />;
      break;
    case 'sync':
      screen = (
        <Suspense fallback={null}>
          <SyncScreen />
        </Suspense>
      );
      break;
  }
  return (
    <div className="mx-auto min-h-dvh max-w-md pb-44">
      {screen}
      <RestTimerBar />
      <Toaster />
      <TabBar />
    </div>
  );
}
