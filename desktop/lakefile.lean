import Lake
open System Lake DSL

package «FolioDesktop» where
  moreLeanArgs := #["-DwarningAsError=true"]
  moreLinkArgs := #["-lwayland-client", "-lxkbcommon", "-lfreetype", "-lharfbuzz", "-lfontconfig", "-ldl", "-lm"]

require «lean-ui» from ".lake/packages/lean-ui/lean"

lean_lib «FolioDesktop» where
  roots := #[`FolioDesktop]

lean_lib «FolioDesktopSpec» where
  roots := #[`FolioDesktop.Spec]

@[default_target]
lean_exe «folio-photos-desktop» where
  root := `FolioDesktop.Main
  supportInterpreter := false
