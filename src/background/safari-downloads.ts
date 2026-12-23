// src/background/safari-downloads.ts

async function urlToDataUrl(url: string): Promise<string> {
  if (url.startsWith('data:')) return url;
  const res = await fetch(url);
  const blob = await res.blob();
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onloadend = () => resolve(reader.result as string);
    reader.onerror = reject;
    reader.readAsDataURL(blob);
  });
}
// inlineimagesforrtfd helper 
async function inlineHtmlImages(html: string): Promise<string> {
  const imgRegex = /<img\b[^>]*?\bsrc=(["'])(https?:\/\/[^"']+)\1[^>]*?>/gi;
  const matches = Array.from(html.matchAll(imgRegex));
  let result = html;

  for (const match of matches) {
    const fullTag = match[0];
    const url = match[2];
    try {
      const dataUrl = await urlToDataUrl(url);
      const updatedTag = fullTag.replace(url, dataUrl);
      result = result.replace(fullTag, updatedTag);
    } catch {
      // Keep original URL if a single image fails to fetch
    }
  }
  return result;
}
export function installSafariDownloadsPolyfill(): void {
  if (typeof chrome === 'undefined' || chrome.downloads) return;

  const listeners = new Set<(delta: chrome.downloads.DownloadDelta) => void>();

  (chrome as any).downloads = {
    onChanged: {
      addListener: (fn: (delta: chrome.downloads.DownloadDelta) => void) => listeners.add(fn),
      removeListener: (fn: (delta: chrome.downloads.DownloadDelta) => void) => listeners.delete(fn),
    },
    download: async (
      options: chrome.downloads.DownloadOptions,
      callback?: (downloadId?: number) => void
    ) => {
      const id = Math.floor(Math.random() * 1_000_000) + 1;
      const cleanFilename = (options.filename || 'xclipper-export').split('/').pop()!;

      try {
        // ── 1. Intercept .rtfd files and send to Swift Native Messaging ──
        if (cleanFilename.endsWith('.rtfd')) {
          const rawHtml = await (await fetch(options.url)).text();
          const htmlText = await inlineHtmlImages(rawHtml);
          const runtime = (globalThis as any).browser?.runtime || chrome.runtime;
          await runtime.sendNativeMessage('application.id', {
            action: 'SAVE_RTFD',
            filename: cleanFilename,
            html: htmlText,
          });

          callback?.(id);
          setTimeout(() => {
            listeners.forEach((fn) => fn({ id, state: { current: 'complete', previous: 'in_progress' } }));
          }, 150);
          return;
        }
        // ── 2. Standard Safari download fallback for all other formats ──
        const dataUrl = await urlToDataUrl(options.url);
        const tabs = await chrome.tabs.query({ url: '*://x.com/*' });
        const targetTab = tabs.find((t) => t.active) || tabs[0];

        if (!targetTab?.id) {
          throw new Error('No open x.com tab available to trigger Safari download.');
        }

        await chrome.tabs.sendMessage(targetTab.id, {
          type: 'SAFARI_TRIGGER_DOWNLOAD',
          url: dataUrl,
          filename: cleanFilename,
        });

        callback?.(id);

        // Notify batch-sink.ts listeners that the download completed
        setTimeout(() => {
          listeners.forEach((fn) => fn({ id, state: { current: 'complete', previous: 'in_progress' } }));
        }, 150);
      } catch (err) {
        (chrome.runtime as any).lastError = { message: String(err) };
        callback?.(undefined);
      }
    },
  };
}
