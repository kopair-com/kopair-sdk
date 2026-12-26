export type Variant = 'A' | 'B' | 'C' | 'D' | 'E' | 'F' | 'G' | 'H';
export interface Context {
  country?: string;
  language?: string;
  viewport?: 'mobile' | 'tablet' | 'desktop';
  referrer?: string;
  utm_source?: string;
  utm_medium?: string;
  utm_campaign?: string;
}
export interface Options { path?: string; variant?: Variant; context?: Context }
export type Decision = {variant: Variant; decision_id: string; visual_changes?: boolean} | {variant: null; decision_id: null};
export interface Receipt { accepted: number; rejected: number; conversions?: number}
export interface TrackOptions {experiment?: string; sessionId?: string; eventId?: string; anonymousId?: string}
export class KopairError extends Error { readonly status: number }
export interface ClientOptions {
  baseUrl?: string;
  timeoutMs?: number;
  autoRefresh?: boolean;
  /** Seconds between configuration updates. Defaults to 60. Use 0 to load once. */
  refreshInterval?: number;
}
export class Kopair {
  static init(options: ClientOptions & {key: string}): Promise<Kopair>;
  constructor(key: string, options?: ClientOptions);
  ready(): Promise<boolean>;
  startLocal(): Promise<void>;
  refreshLocal(): Promise<void>;
  stopLocal(): void;
  getVariant(experiment: string, visitorId: string, options?: Options): Decision;
  getVariantRemote(experiment: string, visitorId: string, options?: Options): Promise<Decision>;
  exposure(decisionId: string): Promise<Receipt>;
  identify(visitorId: string, anonymousId: string): Promise<Receipt>;
  track(visitorId: string, event: string, options?: string | TrackOptions): Promise<Receipt>;
}
