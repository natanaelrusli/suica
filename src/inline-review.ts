/**
 * Inline posting of an Agent Review: findings that name a line of the reviewed diff become diff
 * threads on that line, and the rest of the review stays in one summary note.
 */

/** A top-level list item under a "Findings" heading that starts with a `path:line` code span. */
export interface Finding {
  /** The list number ("3") or, for a bullet, its position among the findings. */
  readonly number: string;
  readonly path: string;
  readonly line: number;
  /** The item without its marker and location, continuation lines included. */
  readonly text: string;
  /** The capitalised severity subheading the item sits under, as in `countFindings`; "" under none. */
  readonly severity: string;
  /** Lines `[start, end)` of the review the item occupies. */
  readonly start: number;
  readonly end: number;
}

const FENCE = /^\s*(```|~~~)/;
const HEADING = /^(#{1,6})\s+(.*)$/;
const LIST_ITEM = /^ {0,3}(?:\d+[.)]|[-*+])\s/;
/** `1. \`path:12\` — text` or `- \`path:12-20\`: text`; a range is placed on its first line. */
const FINDING_ITEM =
  /^( {0,3}(?:(\d+)[.)]|[-*+])\s+)`([^`\s]+):(\d+)(?:[-–]\d+)?`[ \t]*(?:[—–:-][ \t]*)?(.*)$/;

/** A heading such as "Previous review": it lists the earlier review's items, which are not this review's. */
function isPreviousHeading(title: string): boolean {
  return /^\W*previous\b/i.test(title);
}

/** A Findings heading, not a Previous one. */
function isFindingsHeading(title: string): boolean {
  return /\bfindings\b/i.test(title) && !isPreviousHeading(title);
}

/**
 * The findings a review lists under a heading named Findings (with its subheadings, such as one
 * per severity). A heading starting with Previous, inside Findings or not, is left out with its
 * subheadings (a `### Findings` under `## Previous review` included) up to its next sibling, and a
 * finding whose location is not its first code span is left in the summary.
 */
export function extractFindings(markdown: string): Finding[] {
  const lines = markdown.replace(/\r\n/g, "\n").split("\n");
  const findings: Finding[] = [];
  let sectionLevel: number | undefined;
  /** The level of the Previous heading the lines are under, if any. */
  let previousLevel: number | undefined;
  /** Undefined under a subheading that is not a severity. */
  let severity: string | undefined = "";
  let inFence = false;
  let index = 0;
  while (index < lines.length) {
    const line = lines[index] ?? "";
    if (FENCE.test(line)) inFence = !inFence;
    const heading = inFence ? null : HEADING.exec(line);
    if (heading !== null) {
      const level = heading[1]?.length ?? 1;
      const title = heading[2] ?? "";
      if (previousLevel !== undefined && level > previousLevel) {
        // Still under the Previous heading.
      } else if (isFindingsHeading(title)) {
        sectionLevel = level;
        previousLevel = undefined;
        severity = "";
      } else {
        if (sectionLevel !== undefined && level <= sectionLevel) sectionLevel = undefined;
        previousLevel = isPreviousHeading(title) ? level : undefined;
        severity = severityOf(title);
      }
      index += 1;
      continue;
    }
    const label = inFence ? null : BOLD_LABEL.exec(line);
    if (label !== null && sectionLevel !== undefined && previousLevel === undefined) {
      severity = severityOf(label[2] ?? "");
      index += 1;
      continue;
    }
    const match =
      inFence || sectionLevel === undefined || previousLevel !== undefined
        ? null
        : FINDING_ITEM.exec(line);
    if (match === null) {
      index += 1;
      continue;
    }
    const indent = match[1]?.length ?? 0;
    const end = itemEnd(lines, index + 1);
    const continuation = lines
      .slice(index + 1, end)
      .map((rest) => rest.replace(new RegExp(`^ {0,${indent}}`), ""));
    findings.push({
      number: match[2] ?? String(findings.length + 1),
      path: match[3] ?? "",
      line: Number(match[4]),
      text: [match[5] ?? "", ...continuation].join("\n").trim(),
      severity: severity ?? "",
      start: index,
      end,
    });
    index = end;
  }
  return findings;
}

/**
 * Each finding's number, made unique within the review: numbered lists under each severity both
 * start at 1, so a number already used becomes `<number>#<position>` (1-based among all findings).
 * The Lesson occurrence keys of a review's findings are built from these.
 */
export function uniqueFindingNumbers(findings: readonly Pick<Finding, "number">[]): string[] {
  const used = new Set<string>();
  return findings.map((finding, index) => {
    const number = used.has(finding.number)
      ? `${finding.number}#${String(index + 1)}`
      : finding.number;
    used.add(number);
    return number;
  });
}

/** How many findings a review lists under one severity; "" for those under no severity subheading. */
export interface FindingCount {
  readonly severity: string;
  readonly count: number;
}

const SEVERITY_ORDER = ["Blocker", "Major", "Minor", "Nit"];
const LIST_MARKER = /^( *)(?:\d+[.)]|[-*+])\s+(.*)$/;
const NONE_ITEM = /^(none|n\/a|tidak ada)\.?$/i;
/** One word, then the end or a count: `Minor`, `Major (2)`, `Blocker — none`. */
const SEVERITY_HEADING = /^\W*([A-Za-z]+)\s*(?:$|[^A-Za-z\s])/;
/** An unindented line that is only bold text, `**Minor**`: some agents write subheadings so. */
const BOLD_LABEL = /^(\*\*|__)(.+?)\1\s*$/;

/** The severity a subheading names, capitalised, or undefined when it names none. */
function severityOf(title: string): string | undefined {
  const word = SEVERITY_HEADING.exec(title)?.[1];
  return word === undefined
    ? undefined
    : word.charAt(0).toUpperCase() + word.slice(1).toLowerCase();
}

/**
 * Every finding under a heading named Findings, located or not, counted per severity subheading
 * (one word, such as `### Minor`, or a bold line such as `**Minor**`). Items under another
 * subheading, such as `### Outside this
 * diff` or `### Previous review`, are not findings of the MR. Only items at the indent of the section's first item count,
 * so a finding's own Case and Fix bullets do not. Ordered Blocker, Major, Minor, Nit, then other
 * severities as they appear, then the findings without one.
 */
export function countFindings(markdown: string): FindingCount[] {
  const counts = new Map<string, number>();
  let sectionLevel: number | undefined;
  /** The level of the Previous heading the lines are under, if any, as in `extractFindings`. */
  let previousLevel: number | undefined;
  /** Undefined under a subheading that is not a severity. */
  let severity: string | undefined = "";
  let itemIndent: number | undefined;
  let inFence = false;
  for (const line of markdown.replace(/\r\n/g, "\n").split("\n")) {
    if (FENCE.test(line)) inFence = !inFence;
    if (inFence) continue;
    const heading = HEADING.exec(line);
    if (heading !== null) {
      const level = heading[1]?.length ?? 1;
      const title = heading[2] ?? "";
      if (previousLevel !== undefined && level > previousLevel) {
        // Still under the Previous heading.
      } else if (isFindingsHeading(title)) {
        sectionLevel = level;
        previousLevel = undefined;
        severity = "";
        itemIndent = undefined;
      } else {
        if (sectionLevel !== undefined && level <= sectionLevel) sectionLevel = undefined;
        previousLevel = isPreviousHeading(title) ? level : undefined;
        // Outside a section this is reset when the next Findings heading opens one.
        severity = severityOf(title);
      }
      continue;
    }
    const label = BOLD_LABEL.exec(line);
    if (label !== null && sectionLevel !== undefined && previousLevel === undefined) {
      severity = severityOf(label[2] ?? "");
      continue;
    }
    const item =
      sectionLevel === undefined || previousLevel !== undefined ? null : LIST_MARKER.exec(line);
    if (item === null) continue;
    const indent = item[1]?.length ?? 0;
    itemIndent ??= indent;
    if (severity === undefined || indent !== itemIndent) continue;
    if (NONE_ITEM.test((item[2] ?? "").trim())) continue;
    counts.set(severity, (counts.get(severity) ?? 0) + 1);
  }
  const rank = (name: string): number => {
    if (name === "") return SEVERITY_ORDER.length + 1;
    const known = SEVERITY_ORDER.indexOf(name);
    return known === -1 ? SEVERITY_ORDER.length : known;
  };
  // A stable sort keeps other severities in the order they appeared.
  return [...counts]
    .map(([name, count]) => ({ severity: name, count }))
    .sort((a, b) => rank(a.severity) - rank(b.severity));
}

/** `fixed` on its own; `not fixed`, `partly fixed`, `partially fixed` and `unfixed` are open. */
const FIXED = /\bfixed\b/i;
const OPEN = /\b(?:not|partly|partially)\s+fixed\b|\bunfixed\b/i;

/**
 * How many items of the review's Previous section (an Agent Re-review's check of the earlier
 * review) are still open: everything not marked fixed, since the wording is a model's. Counted
 * like `countFindings`: top-level items only, none-items and code fences skipped.
 */
export function countOpenPreviousItems(markdown: string): number {
  return openPreviousItems(markdown).length;
}

/** The text of each open item of the review's Previous section; see `countOpenPreviousItems`. */
function openPreviousItems(markdown: string): string[] {
  const open: string[] = [];
  let previousLevel: number | undefined;
  let itemIndent: number | undefined;
  let inFence = false;
  for (const line of markdown.replace(/\r\n/g, "\n").split("\n")) {
    if (FENCE.test(line)) inFence = !inFence;
    if (inFence) continue;
    const heading = HEADING.exec(line);
    if (heading !== null) {
      const level = heading[1]?.length ?? 1;
      const title = heading[2] ?? "";
      if (previousLevel !== undefined && level > previousLevel) continue;
      previousLevel = isPreviousHeading(title) ? level : undefined;
      itemIndent = undefined;
      continue;
    }
    const item = previousLevel === undefined ? null : LIST_MARKER.exec(line);
    if (item === null) continue;
    const indent = item[1]?.length ?? 0;
    itemIndent ??= indent;
    const text = (item[2] ?? "").trim();
    if (indent !== itemIndent || NONE_ITEM.test(text)) continue;
    if (!FIXED.test(text) || OPEN.test(text)) open.push(text);
  }
  return open;
}

/** How strict automatic approval is (`review.approveWhen`), from the most lenient. */
export const APPROVE_WHEN = ["minor", "nit", "clean"] as const;
export type ApproveWhen = (typeof APPROVE_WHEN)[number];

/** Per `ApproveWhen`, the severities that do not hold up an approval. */
const LEFT_ALLOWED: Record<ApproveWhen, ReadonlySet<string>> = {
  minor: new Set(["Minor", "Nit"]),
  nit: new Set(["Nit"]),
  clean: new Set(),
};
const SEVERITY_WORD = /\b(?:blocker|critical|major|minor|nit)\b/gi;

/** True when the text names a severity, and every severity it names is allowed. */
function namesOnly(text: string, allowed: ReadonlySet<string>): boolean {
  const named = text.match(SEVERITY_WORD) ?? [];
  return (
    named.length > 0 &&
    named.every((word) => allowed.has(word.charAt(0).toUpperCase() + word.slice(1).toLowerCase()))
  );
}

/**
 * True when only what `when` lets through is left. `minor` (the default): every finding is under
 * a Minor or Nit subheading, and every open item of the Previous section names Minor or Nit and
 * nothing more serious. `nit`: the same with Nit only. `clean`: no finding and no open item. A
 * finding or open item without a severity counts as serious, since the wording is a model's.
 */
export function isReadyToApprove(markdown: string, when: ApproveWhen = "minor"): boolean {
  // A template review that says "no" is never ready, and one that says "yes" must match its findings.
  if (/^\s*ready to approve:\s*no\s*$/im.test(markdown)) return false;
  return leavesOnly(markdown, when);
}

/** `isReadyToApprove` by the findings and open items alone, whatever the review concludes. */
export function leavesOnly(markdown: string, when: ApproveWhen): boolean {
  const allowed = LEFT_ALLOWED[when];
  return (
    countFindings(markdown).every((each) => allowed.has(each.severity)) &&
    openPreviousItems(markdown).every((text) => namesOnly(text, allowed))
  );
}

/**
 * True when a review has no findings and no open item in its Previous section: what an Agent
 * Re-review must say before the agent approves the MR.
 */
export function isCleanReview(markdown: string): boolean {
  return (
    countFindings(markdown).every((each) => each.count === 0) &&
    countOpenPreviousItems(markdown) === 0
  );
}

/** The line after an item: the next item, a heading, or an unindented line after a blank one. */
function itemEnd(lines: readonly string[], from: number): number {
  let inFence = false;
  let last = from;
  for (let index = from; index < lines.length; index += 1) {
    const line = lines[index] ?? "";
    if (FENCE.test(line)) {
      inFence = !inFence;
      last = index + 1;
      continue;
    }
    if (inFence) {
      last = index + 1;
      continue;
    }
    if (line.trim() === "") continue;
    const afterBlank = index > last;
    if (LIST_ITEM.test(line) || HEADING.test(line) || (afterBlank && !/^\s/.test(line))) break;
    last = index + 1;
  }
  return last;
}

/**
 * The lines of the new file a unified diff shows, each with its line in the old file: null for
 * an added line, a number for an unchanged context line. Removed lines have no new line.
 */
export function diffLines(diff: string): Map<number, number | null> {
  const lines = new Map<number, number | null>();
  let oldLine = 0;
  let newLine = 0;
  for (const line of diff.split("\n")) {
    const hunk = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/.exec(line);
    if (hunk !== null) {
      oldLine = Number(hunk[1]);
      newLine = Number(hunk[2]);
    } else if (newLine === 0 || line.startsWith("\\")) {
      // Before the first hunk, or "\ No newline at end of file".
    } else if (line.startsWith("+")) {
      lines.set(newLine, null);
      newLine += 1;
    } else if (line.startsWith("-")) {
      oldLine += 1;
    } else {
      lines.set(newLine, oldLine);
      oldLine += 1;
      newLine += 1;
    }
  }
  return lines;
}

export interface VersionDiffFile {
  readonly oldPath: string;
  readonly newPath: string;
  readonly diff: string;
}

export interface DiffRefs {
  readonly baseSha: string;
  readonly startSha: string;
  readonly headSha: string;
}

/** The `position` GitLab takes for a diff thread on a text line. */
export interface ThreadPosition {
  readonly position_type: "text";
  readonly base_sha: string;
  readonly start_sha: string;
  readonly head_sha: string;
  readonly old_path: string;
  readonly new_path: string;
  readonly new_line: number;
  /** Set for an unchanged line, which GitLab places by both numbers. */
  readonly old_line?: number;
}

/**
 * Where each finding goes in the diff, or undefined when its file or line is not in it. The
 * model reads the checkout in ./repo, so a `repo/` or `./` prefix on the path is dropped.
 */
export function placeFinding(
  finding: Finding,
  files: readonly VersionDiffFile[],
  refs: DiffRefs,
): ThreadPosition | undefined {
  const path = finding.path.replace(/^(\.\/)?(repo\/)?/, "");
  const file = files.find((candidate) => candidate.newPath === path);
  if (file === undefined) return undefined;
  const lines = diffLines(file.diff);
  if (!lines.has(finding.line)) return undefined;
  const oldLine = lines.get(finding.line);
  return {
    position_type: "text",
    base_sha: refs.baseSha,
    start_sha: refs.startSha,
    head_sha: refs.headSha,
    old_path: file.oldPath,
    new_path: file.newPath,
    new_line: finding.line,
    ...(oldLine === null || oldLine === undefined ? {} : { old_line: oldLine }),
  };
}

/** The review with each finding posted as a thread cut down to a pointer to it. */
export function summaryWithout(markdown: string, posted: readonly Finding[]): string {
  const lines = markdown.replace(/\r\n/g, "\n").split("\n");
  const byStart = new Map(posted.map((finding) => [finding.start, finding]));
  const out: string[] = [];
  for (let index = 0; index < lines.length; index += 1) {
    const finding = byStart.get(index);
    if (finding === undefined) {
      out.push(lines[index] ?? "");
      continue;
    }
    const location = /^(.*?`[^`]+`)/.exec(lines[index] ?? "")?.[1] ?? "";
    out.push(`${location} — posted as an inline comment on that line.`);
    index = finding.end - 1;
  }
  return out.join("\n");
}
