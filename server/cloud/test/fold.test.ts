import { describe, expect, it } from "vitest";
import { fold, words } from "../src/fold";

describe("fold", () => {
  it("drops case and accents, composed or not", () => {
    expect(["ORÇAMENTO", "orcamento", "Orçamento", "Orçamento".normalize("NFD")].map(fold))
      .toEqual(Array(4).fill("orcamento"));
  });

  it("keeps Hangul syllables whole, so text does not grow and half a syllable doesn't match", () => {
    expect(fold("한국어")).toBe("한국어");
    expect(fold("한").includes(fold("하"))).toBe(false);
  });
});

describe("words", () => {
  it("splits on anything that isn't a letter or a digit", () => {
    expect(words("a-b, c1")).toEqual(["a", "b", "c1"]);
    expect(words(" — ")).toEqual([]);
  });
});
