# JSON Schemas for the config files an operator edits by hand, at
# /etc/tricca-autopipette/schemas/. The local-config repo's
# .vscode/settings.json points VS Code (Remote-SSH) at them, so a wrong key
# or value in a pipette, gantry, liquid, locations or system file is
# underlined, with each field's description on hover.
#
# Generated at build time by Tricca_AutoPipette's scripts/export_schemas.py
# from the pinned tricca-src, so they always match the tapd on the machine.
# The file names are part of that settings.json; keep them stable.
{ configSchemas, ... }:
{
  config.environment.etc."tricca-autopipette/schemas".source = configSchemas;
}
