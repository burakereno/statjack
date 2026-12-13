import Darwin
import Foundation

// Called only by the installer, after verifying the staged bundle. Both paths
// must be on the same volume. An unsupported swap leaves both bundles intact.
let args = CommandLine.arguments
guard args.count == 3 else { exit(EX_USAGE) }
let target = URL(fileURLWithPath: args[1]).standardizedFileURL
let staged = URL(fileURLWithPath: args[2]).standardizedFileURL
let stagingRoot = staged.deletingLastPathComponent()
guard target.pathExtension == "app", staged.lastPathComponent == "StatJack.app",
      stagingRoot.lastPathComponent.hasPrefix(".StatJack.update."),
      target.deletingLastPathComponent() == stagingRoot.deletingLastPathComponent(),
      [target, staged, stagingRoot].allSatisfy({ url in
          guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
          return values.isDirectory == true && values.isSymbolicLink == false
      }) else { exit(EX_DATAERR) }
if renamex_np(target.path, staged.path, UInt32(RENAME_SWAP)) != 0 {
    perror("Could not exchange application bundles")
    exit(EX_IOERR)
}
