/**
 * Mirai360 GLB Web Compressor (Draco Geometry + WebP Textures)
 * Uso:
 *   node compress-glb.mjs "<entrada.glb>" ["<saida.glb>"] [maxTexSize=2048]
 * Se <saida.glb> for igual a <entrada.glb> (ou "--inplace"), comprime no próprio arquivo com segurança.
 */

import fs from 'node:fs';
import path from 'node:path';
import { NodeIO } from '@gltf-transform/core';
import { ALL_EXTENSIONS } from '@gltf-transform/extensions';
import { dedup, prune, draco, textureCompress } from '@gltf-transform/functions';
import draco3d from 'draco3dgltf';
import sharp from 'sharp';

async function main() {
  const args = process.argv.slice(2);
  if (args.length < 1) {
    console.error('Uso: node compress-glb.mjs <input.glb> [output.glb|--inplace] [maxTexSize=2048]');
    process.exit(1);
  }

  const inputPath = path.resolve(args[0]);
  if (!fs.existsSync(inputPath)) {
    console.error(`[Mirai360 Compress] Arquivo não encontrado: ${inputPath}`);
    process.exit(1);
  }

  const inplace = !args[1] || args[1] === '--inplace' || path.resolve(args[1]) === inputPath;
  const outputPath = inplace
    ? inputPath
    : path.resolve(args[1]);
  const maxTexSize = Math.max(256, parseInt(args[2] || '2048', 10) || 2048);

  const t0 = performance.now();
  const origBytes = fs.statSync(inputPath).size;
  console.log(`[Mirai360 Compress] Lendo: ${path.basename(inputPath)} (${(origBytes / 1048576).toFixed(2)} MB)...`);

  const io = new NodeIO()
    .registerExtensions(ALL_EXTENSIONS)
    .registerDependencies({
      'draco3d.decoder': await draco3d.createDecoderModule(),
      'draco3d.encoder': await draco3d.createEncoderModule(),
    });

  const document = await io.read(inputPath);

  console.log(`[Mirai360 Compress] Otimizando malhas (Draco 14-bit) e texturas (WebP até ${maxTexSize}px)...`);
  await document.transform(
    dedup(),
    prune(),
    textureCompress({
      encoder: sharp,
      targetFormat: 'webp',
      resize: [maxTexSize, maxTexSize],
      quality: 86,
    }),
    draco({
      method: 'edgebreaker',
      quantizePosition: 14,
      quantizeNormal: 10,
      quantizeTexcoord: 12,
      quantizeColor: 8,
    })
  );

  const tmpOut = inplace ? `${outputPath}.mirai_tmp.glb` : outputPath;
  await io.write(tmpOut, document);

  if (inplace) {
    fs.renameSync(tmpOut, outputPath);
  }

  const finalBytes = fs.statSync(outputPath).size;
  const pct = ((1 - finalBytes / origBytes) * 100).toFixed(1);
  const secs = ((performance.now() - t0) / 1000).toFixed(1);

  console.log(
    `[Mirai360 Compress] CONCLUÍDO em ${secs}s! ${(origBytes / 1048576).toFixed(2)} MB -> ${(finalBytes / 1048576).toFixed(2)} MB (-${pct}%)`
  );
  console.log(`[Mirai360 Compress] Salvo em: ${outputPath}`);
}

main().catch((err) => {
  console.error('[Mirai360 Compress] ERRO:', err);
  process.exit(1);
});
