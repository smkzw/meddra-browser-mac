export type Mode = "zh" | "en" | "both";
export type Level = "SOC" | "HLGT" | "HLT" | "PT" | "LLT" | "SMQ";
export type Category = "exact" | "lexical" | "synonym" | "contains" | "code" | "fuzzy" | "smq";
export type Tab = "search" | "browse" | "coding" | "settings";
export type Theme = "system" | "light" | "dark";

export interface Term {
  level: Level;
  level_label: string;
  code: string;
  en_name: string;
  zh_name: string;
  is_current: string;
  parent_code?: string;
  children_count?: number;
  has_children?: boolean;
  abbrev?: string;
}

export interface Hit extends Term {
  category: string;
  category_label: string;
  matched_field: string;
  reason: string;
  score: number;
  version?: string;
}

export interface Group {
  category: Category;
  label: string;
  results: Hit[];
  count: number;
  total_count: number;
}

export interface SearchPage {
  query: string;
  groups: Group[];
  count: number;
  total_count: number;
  next_offset: number | null;
}

export interface AdvancedPage {
  results: Hit[];
  count: number;
  total_count: number;
  next_offset: number | null;
}

export interface Hierarchy {
  primary_soc: string;
  soc_abbrev: string;
  soc_code: string;
  en_soc_name: string;
  zh_soc_name: string;
  hlgt_code: string;
  en_hlgt_name: string;
  zh_hlgt_name: string;
  hlt_code: string;
  en_hlt_name: string;
  zh_hlt_name: string;
  pt_code: string;
  en_pt_name: string;
  zh_pt_name: string;
}

export interface Membership {
  smq_code: string;
  term_code: string;
  term_level: string;
  scope: string;
  scope_label: string;
  status: string;
  status_label: string;
  category: string;
  en_name: string;
  zh_name: string;
  smq_en_name: string;
  smq_zh_name: string;
}

export interface Details {
  found: boolean;
  term: Term;
  hierarchies: Hierarchy[];
  parents: Term[];
  children: Term[];
  smq_memberships: Membership[];
}

export interface Smq {
  smq_code: string;
  code: string;
  level: "SMQ";
  level_label: string;
  en_name: string;
  zh_name: string;
  smq_level: string;
  en_description: string;
  zh_description: string;
  en_source: string;
  zh_source: string;
  en_note: string;
  zh_note: string;
  version: string;
  status: string;
  algorithmic: string;
}

export interface SmqContent {
  smq_code: string;
  term_code: string;
  term_level: string;
  scope: string;
  scope_label: string;
  status: string;
  status_label: string;
  category: string;
  en_name: string;
  zh_name: string;
}

export interface SmqDetails {
  found: boolean;
  smq: Smq;
  parents: Smq[];
  children: Smq[];
  content: SmqContent[];
}

export interface Release {
  version: string;
  complete: boolean;
  usable: boolean;
  available_languages: string[];
  missing_languages: string[];
  source_conflicts?: string[];
}

export interface IndexState {
  version: string | null;
  state: "pending" | "running" | "ready" | "error";
  phase: string;
  message: string;
  percent: number;
  processed_rows: number;
  error: string;
}

export interface SourceRoot {
  id: string;
  label: string;
  exists: boolean;
  release_count: number;
  releases: Release[];
}

export interface Dictionary {
  version: string;
  available_languages: string[];
  source_signature: string;
  search_levels: Level[];
  term_counts: { level: string; n: number }[];
  smq_count: number;
  skipped_rows: number;
}

export interface Bootstrap {
  runtime: RuntimeInfo;
  releases: Release[];
  roots: SourceRoot[];
  index: IndexState;
  dictionary: Dictionary | null;
}

export interface RuntimeInfo {
  app_name: string;
  version: string;
  distribution_mode: "portable" | "local" | "free_mac";
  instance_id: string;
  shutdown_available: boolean;
}

export interface Suggestion extends Term {
  match_type: string;
  score: number;
  reason: string;
  pt: Suggestion | null;
}

export interface SuggestResult {
  query: string;
  best: Suggestion | null;
  pt: Suggestion | null;
  candidates: Suggestion[];
  status: "suggested" | "no_match";
}

export interface Occurrence {
  sheet: string;
  column: string;
  excel_row: number;
  [meta: string]: string | number;
}

export interface UniqueTerm {
  term: string;
  coding_type: string;
  count: number;
  occurrences: Occurrence[];
}

export interface Listing {
  filename: string;
  sheets: { sheet: string; headers: string[]; row_count: number; coding_columns: { column: string; coding_type: string }[] }[];
  coding_targets: { sheet: string; column: string; coding_type: string; row_count: number; non_empty_count: number }[];
  unique_terms: UniqueTerm[];
  stats: { sheet_count: number; data_rows: number; target_count: number; unique_term_count: number; occurrence_count: number };
}

/** One review decision, keyed by `${coding_type}|${term}`. Confirmed codes are flat (`pt_code`, `llt_code`, …) or nested (`pt`, `llt`). */
export interface Decision {
  status: "pending" | "accepted" | "edited" | "rejected";
  source?: string;
  match_type?: string;
  score?: number;
  note?: string;
  pt_code?: string;
  pt_zh?: string;
  pt_en?: string;
  llt_code?: string;
  llt_zh?: string;
  llt_en?: string;
  pt?: Suggestion;
  llt?: Suggestion;
  meddra_version?: string;
  source_identity?: string;
  [key: string]: unknown;
}

export interface SynonymRow {
  lang: string;
  phrase: string;
  synonym_group: string;
  weight: number;
}

export interface HistoryEntry {
  action: string;
  text: string;
  at: string;
  level?: Level;
  code?: string;
  version?: string;
}

export interface Options {
  synonyms: boolean;
  diacritics: boolean;
  nonCurrent: boolean;
}

export interface Confirm {
  title: string;
  body: string;
  warning?: string;
  actions: { label: string; kind?: "primary" | "danger"; value?: boolean | string }[];
}

declare global {
  interface Window {
    __meddraHasUnsavedWork?: boolean;
    webkit?: { messageHandlers?: { chooseDictionary?: { postMessage: (message: unknown) => Promise<unknown> } } };
  }
}
