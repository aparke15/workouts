import type { SharedEntry } from '../domain/library';
import { reportUrl } from '../domain/report';

/** Starts an email to us. About a shared exercise, it names it; otherwise it carries nothing from the app. */
export function ReportProblem({ about }: { about?: SharedEntry }) {
  return (
    <a className="self-start py-1 text-sm text-dim underline underline-offset-2" href={reportUrl(about)}>
      report a problem
    </a>
  );
}
