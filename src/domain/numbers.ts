/** 65 → "65", 27.5 → "27.5", 2.25 → "2.25". */
export const fmtNum = (n: number): string => (Number.isInteger(n) ? String(n) : n.toFixed(2).replace(/0+$/, '').replace(/\.$/, ''));
