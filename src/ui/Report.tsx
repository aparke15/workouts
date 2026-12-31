/** Where reports go. */
const SUPPORT_EMAIL = 'support@integratedsoftware.dev';

/** Starts an email to us. It carries nothing from the app: no note, name or address. */
export function ReportProblem() {
  return (
    <a
      className="self-start py-1 text-sm text-dim underline underline-offset-2"
      href={`mailto:${SUPPORT_EMAIL}?subject=${encodeURIComponent('workout guy: report a problem')}&body=${encodeURIComponent('what happened:\n\n')}`}
    >
      report a problem
    </a>
  );
}
