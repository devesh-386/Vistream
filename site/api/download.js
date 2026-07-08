export default async function handler(req, res) {
  const ZIP_URL =
    'https://github.com/devesh-386/Vistream/releases/download/v1.0.0/ViStream-v1.0.0-windows.zip';

  const upstream = await fetch(ZIP_URL, { redirect: 'follow' });

  if (!upstream.ok) {
    res.status(502).send('Failed to fetch ViStream build');
    return;
  }

  res.setHeader('Content-Type', 'application/zip');
  res.setHeader('Content-Disposition', 'attachment; filename="ViStream-v1.0.0-windows.zip"');

  const contentLength = upstream.headers.get('content-length');
  if (contentLength) res.setHeader('Content-Length', contentLength);

  const reader = upstream.body.getReader();
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    res.write(Buffer.from(value));
  }
  res.end();
}
