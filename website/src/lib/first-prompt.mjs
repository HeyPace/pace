export function firstPromptHandler(sample, button, browser) {
  let recorded = false;
  return async () => {
    try {
      await browser.navigator.clipboard.writeText(sample.textContent.trim());
    } catch {
      const selection = browser.getSelection?.();
      if (selection) {
        selection.selectAllChildren(sample);
      }
      button.textContent = selection?.toString().trim() === sample.textContent.trim()
        ? "Selected · Use Copy"
        : "Select and copy the sample above";
      return;
    }
    button.textContent = "Copied · Paste into Pace";
    if (!recorded && browser.appHealth) {
      recorded = true;
      browser.appHealth.track("pace_first_prompt_copied");
    }
  };
}
