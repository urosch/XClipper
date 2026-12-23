// src/background/rtfd-export.ts

type RtfdSegment =
  | { type: 'text'; text: string }
  | { type: 'image'; base64: string; ext: string };

async function fetchBytes(url: string): Promise<Uint8Array | null> {
  try {
    const res = await fetch(url);
    if (!res.ok) return null;
    return new Uint8Array(await res.arrayBuffer());
  } catch {
    return null;
  }
}

export async function saveMarkdownAsRtfd(
  markdown: string,
  filename: string,
  convertToHeif: boolean
): Promise<void> {
  const segments: RtfdSegment[] = [];
  const mdImgRegex = /!\[([^\]]*)\]\((https?:\/\/[^)\s]+)\)/g;

  let lastIndex = 0;
  for (const match of markdown.matchAll(mdImgRegex)) {
    const matchStart = match.index ?? 0;

    if (matchStart > lastIndex) {
      const textChunk = markdown.slice(lastIndex, matchStart);
      if (textChunk.trim()) {
        segments.push({ type: 'text', text: textChunk });
      }
    }

    let cleanUrl = match[2].replace(/&amp;/g, '&');
    if (cleanUrl.includes('twimg.com') && cleanUrl.includes('format=webp')) {
      cleanUrl = cleanUrl.replace('format=webp', 'format=jpg');
    }

    const bytes = await fetchBytes(cleanUrl);
    if (bytes && bytes.length > 0) {
      const isPng = bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4E && bytes[3] === 0x47;
      const isGif = bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46;
      const ext = isPng ? 'png' : isGif ? 'gif' : 'jpg';

      let binary = '';
      for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
      segments.push({ type: 'image', base64: btoa(binary), ext });
    }

    lastIndex = matchStart + match[0].length;
  }

  if (lastIndex < markdown.length) {
    const tailText = markdown.slice(lastIndex);
    if (tailText.trim()) {
      segments.push({ type: 'text', text: tailText });
    }
  }

  const runtime = (globalThis as any).browser?.runtime || chrome.runtime;
  const cleanFilename = filename.split('/').pop()!;
  await runtime.sendNativeMessage('application.id', {
    action: 'SAVE_RTFD',
    filename: cleanFilename,
    convertToHeif,
    segments,
  });
}
