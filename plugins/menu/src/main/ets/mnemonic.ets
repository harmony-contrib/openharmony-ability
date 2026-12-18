export interface NamedMenuItem {
  text?: string;
}

/**
 * Strips desktop menu mnemonic markers (`&File` -> `File`, `Save && Exit` -> `Save & Exit`).
 * Single-pass scanner with no RegExp allocation or sentinel characters.
 */
export function stripMnemonics(text: string): string {
  if (!text.includes("&")) {
    return text;
  }
  let out = "";
  for (let i = 0; i < text.length; i++) {
    if (text.charCodeAt(i) === 38) {
      if (i + 1 < text.length && text.charCodeAt(i + 1) === 38) {
        out += "&";
        i++;
      }
      continue;
    }
    out += text.charAt(i);
  }
  return out;
}

/**
 * Looks up a menubar item by name with three-pass precedence:
 * 1. Exact raw text match (`item.text === menuName`).
 * 2. Displayed label match (`stripMnemonics(item.text) === menuName`, e.g. `"R&&D"` vs `"R&D"`).
 * 3. Mnemonic-stripped match (`stripMnemonics(item.text) === stripMnemonics(menuName)`).
 */
export function findMenubarItemByName<T extends NamedMenuItem>(
  items: T[],
  menuName: string,
): T | undefined {
  const exact = items.find((item: T): boolean => item.text === menuName);
  if (exact !== undefined) {
    return exact;
  }
  const displayMatch = items.find(
    (item: T): boolean => stripMnemonics(item.text ?? "") === menuName,
  );
  if (displayMatch !== undefined) {
    return displayMatch;
  }
  const strippedQuery = stripMnemonics(menuName);
  return items.find((item: T): boolean => stripMnemonics(item.text ?? "") === strippedQuery);
}
