/// Navigation policy for the embedded DSH site.
enum WorkspacePilotWebNavigation { stay, external, block }

WorkspacePilotWebNavigation dshWebNavigation(Uri base, String url, bool isMainFrame) {
  if (!isMainFrame) return WorkspacePilotWebNavigation.stay;
  final target = Uri.tryParse(url);
  if (target == null) return WorkspacePilotWebNavigation.block;
  final web = target.scheme == 'http' || target.scheme == 'https';
  if (web && target.host.isNotEmpty) {
    if (target.scheme == base.scheme && target.host == base.host && target.port == base.port) {
      return WorkspacePilotWebNavigation.stay;
    }
    return WorkspacePilotWebNavigation.external;
  }
  return target.scheme == 'mailto' ? WorkspacePilotWebNavigation.external : WorkspacePilotWebNavigation.block;
}
