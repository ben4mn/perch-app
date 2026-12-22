/**
 * The fetch queue: pending cards, filled one at a time in this process. It lives in memory; the cards
 * themselves say what is pending, so the Relay queues every pending card again when it starts.
 */
export class FetchQueue {
  private waiting: string[] = [];
  private queued = new Set<string>();
  private running = false;
  private idlers: (() => void)[] = [];
  private timers = new Map<string, NodeJS.Timeout>();
  private stopped = false;

  constructor(private work: (path: string) => Promise<void>, private log: (line: string) => void = () => undefined) {}

  add(path: string) {
    if (this.stopped || this.queued.has(path)) return;
    this.queued.add(path);
    this.waiting.push(path);
    void this.run();
  }

  /** Queues a path again after a pause, as when GitHub couldn't be reached. A later call replaces an earlier one. */
  later(path: string, ms: number) {
    if (this.stopped) return;
    clearTimeout(this.timers.get(path));
    const timer = setTimeout(() => {
      this.timers.delete(path);
      this.add(path);
    }, ms);
    timer.unref();
    this.timers.set(path, timer);
  }

  /** Cancels every pause and takes no more work. */
  stop() {
    this.stopped = true;
    for (const timer of this.timers.values()) clearTimeout(timer);
    this.timers.clear();
    this.waiting = [];
  }

  get size(): number {
    return this.queued.size;
  }

  /** Resolves once nothing is waiting or running. Paths waiting out a pause don't count. */
  idle(): Promise<void> {
    if (!this.running && !this.waiting.length) return Promise.resolve();
    return new Promise((resolve) => this.idlers.push(resolve));
  }

  private async run() {
    if (this.running) return;
    this.running = true;
    while (this.waiting.length) {
      const path = this.waiting.shift()!;
      try {
        await this.work(path);
      } catch (error: any) {
        this.log(`Clips: couldn't fill ${path}: ${error?.message ?? error}. It stays pending until the Relay restarts.`);
      } finally {
        this.queued.delete(path);
      }
    }
    this.running = false;
    for (const resolve of this.idlers.splice(0)) resolve();
  }
}
