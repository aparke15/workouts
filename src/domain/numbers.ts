/** 65 → "65", 27.5 → "27.5", 2.25 → "2.25". */
export const fmtNum = (n: number): string => (Number.isInteger(n) ? String(n) : n.toFixed(2).replace(/0+$/, '').replace(/\.$/, ''));

/** To two decimals: no 147.99999 from adding and multiplying weights. */
export const round = (n: number): number => Math.round(n * 100) / 100;
