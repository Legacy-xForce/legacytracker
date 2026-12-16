export interface CircuitBreakerOptions {
  /** Consecutive failures that open the circuit. */
  failureThreshold?: number;
  /** How long it stays open before one request may try again. */
  openMs?: number;
  now?: () => number;
}

/**
 * Stops calling a dead dependency: after a few failures in a row, requests are
 * refused for a while instead of each one waiting out its own timeout.
 */
export class CircuitBreaker {
  private failures = 0;
  private openUntil = 0;
  private readonly threshold: number;
  private readonly openMs: number;
  private readonly now: () => number;

  constructor(options: CircuitBreakerOptions = {}) {
    this.threshold = options.failureThreshold ?? 3;
    this.openMs = options.openMs ?? 30_000;
    this.now = options.now ?? Date.now;
  }

  /** Whether a request may go out now. */
  allow(): boolean {
    return this.now() >= this.openUntil;
  }

  get isOpen(): boolean {
    return !this.allow();
  }

  success(): void {
    this.failures = 0;
    this.openUntil = 0;
  }

  failure(): void {
    this.failures++;
    if (this.failures >= this.threshold) {
      this.openUntil = this.now() + this.openMs;
      // After the pause one probe decides: another failure reopens at once.
      this.failures = this.threshold - 1;
    }
  }
}
