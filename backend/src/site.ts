import fs from 'fs/promises';
import path from 'path';
import type { Hono } from 'hono';

const SITE_FOLDERS = ['../website', 'website', 'public'];
const DOWNLOAD_FOLDERS = ['../dist', 'public/downloads', '../website/downloads'];
/** The only files people can download. Anything else in those folders stays private. */
const DOWNLOADS = ['Sidebrief.dmg', 'Sidebrief.zip'];

async function readFirst(folders: string[], name: string): Promise<Buffer | null> {
  for (const folder of folders) {
    try {
      return await fs.readFile(path.resolve(folder, name));
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error;
    }
  }
  return null;
}

export async function downloadExists(name: string): Promise<boolean> {
  const checks = DOWNLOAD_FOLDERS.map((folder) =>
    fs.access(path.resolve(folder, name)).then(() => true, () => false)
  );
  return (await Promise.all(checks)).includes(true);
}

export function serveSite(app: Hono): void {
  const pages: Record<string, string> = {
    '/': 'index.html', '/docs': 'index.html', '/support': 'index.html', '/success': 'success.html',
  };
  for (const [route, file] of Object.entries(pages)) {
    app.get(route, async (c) => {
      const page = await readFirst(SITE_FOLDERS, file);
      return page ? c.html(page.toString('utf-8')) : c.notFound();
    });
  }

  app.get('/style.css', async (c) => {
    const style = await readFirst(SITE_FOLDERS, 'style.css');
    return style ? c.body(style.toString('utf-8'), 200, { 'Content-Type': 'text/css' }) : c.notFound();
  });

  app.get('/downloads/:name', async (c) => {
    const name = c.req.param('name');
    const file = DOWNLOADS.includes(name) ? await readFirst(DOWNLOAD_FOLDERS, name) : null;
    if (!file) return c.text('That download is not available.', 404);
    return c.body(new Uint8Array(file), 200, {
      'Content-Disposition': `attachment; filename="${name}"`,
      'Content-Type': 'application/octet-stream',
    });
  });
}
