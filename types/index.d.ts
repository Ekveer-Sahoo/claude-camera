/** An iPhone this Mac can use as a camera. */
export type Phone = {
  /** The camera's unique id on this Mac. */
  id: string
  /** Its model, as the phone reports it: `iPhone16,2`. */
  model: string
  /** What the person reads: `iPhone 15 Pro Max`. */
  label: string
}

declare module 'claude-code' {
  interface PluginState {
    'iphone-camera': {
      /** What is happening now, as the band says it; null when idle. */
      busy: string | null
      /** The iPhones found when the mod last looked. */
      phones: Phone[]
      /** The id of the iPhone the person picked; null for the first found. */
      chosen: string | null
    }
  }
}
