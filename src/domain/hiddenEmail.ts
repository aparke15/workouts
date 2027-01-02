/*
 * Apple's "Hide My Email" gives an app a random address that forwards to the person's own (iPhone:
 * HiddenEmail.swift). Mail sent there arrives, but as a name it says nothing about who they are.
 */
const DOMAIN = '@privaterelay.appleid.com';

export const isHiddenEmail = (address: string | undefined): boolean => address?.toLowerCase().endsWith(DOMAIN) ?? false;

/** What to call a trainer, from the only thing a client knows about them: their address. */
export const trainerName = (address: string | undefined): string => (address && !isHiddenEmail(address) ? address : 'your trainer');

/** Tells two trainers with hidden addresses apart in a list. */
export const hiddenDetail = (address: string | undefined): string | undefined =>
  address && isHiddenEmail(address) ? `hidden email ${address.split('@')[0]}` : undefined;
