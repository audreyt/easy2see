// Ordinary builds have no packaged Easy2See miniapps. The Easy2See build
// prepares this catalog from the public miniapp sources before Metro runs.
export const BUNDLED_MINIAPPS: readonly {
  packageName: string
  version: string
  module: number
}[] = []
