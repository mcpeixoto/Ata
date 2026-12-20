// Search matches substrings without case or accents, like the Mac app's own agent server
// ("orca" finds "Orçamento"). FTS5 matches whole tokens or prefixes, so it can't.

/**
 * Text as it is searched. The last step puts Hangul back together: NFD splits each
 * syllable into letters, which triples its size and would let half a syllable match.
 */
export const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").normalize("NFC").toLowerCase();

/** The words of a query. Fold the query first. */
export const words = (q: string) => q.split(/[^\p{L}\p{N}\p{M}]+/u).filter(Boolean);
