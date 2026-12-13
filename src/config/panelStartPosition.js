export function resolvePanelStartPosition(savedPosition, platform) {
  if (
    savedPosition === "bottom-left" ||
    savedPosition === "center" ||
    savedPosition === "bottom-right"
  ) {
    return savedPosition;
  }
  return platform === "win32" || platform === "linux" ? "center" : "bottom-right";
}
