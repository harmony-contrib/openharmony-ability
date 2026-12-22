import { common } from "@kit.AbilityKit";

/** Resolve a localized resource string for searching the card's visible text. */
export function demoResourceText(
  context: common.UIAbilityContext | undefined,
  value: ResourceStr,
): string {
  if (typeof value === "string") {
    return value;
  }
  if (context === undefined) {
    return "";
  }
  try {
    return context.resourceManager.getStringSync(value.id);
  } catch {
    return "";
  }
}

/** Every whitespace-separated term must match at least one visible card field. */
export function demoMatchesSearch(
  query: string,
  checkId: string,
  eyebrow: string,
  reference: string,
  visibleText: string[],
): boolean {
  const normalized = query.trim().toLowerCase();
  if (normalized === "") {
    return true;
  }
  const haystack = [checkId, eyebrow, reference, ...visibleText].join(" ").toLowerCase();
  return normalized.split(/\s+/).every((term: string): boolean => haystack.includes(term));
}
