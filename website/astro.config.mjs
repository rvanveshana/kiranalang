import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

const kiranaGrammarPath = fileURLToPath(
  new URL('../editors/vscode/syntaxes/kirana.tmLanguage.json', import.meta.url)
);
const kiranaGrammar = {
  ...JSON.parse(fs.readFileSync(kiranaGrammarPath, 'utf8')),
  name: 'kirana',
  aliases: ['kiranalang', 'krn'],
};

const docsBase = (process.env.DOCS_BASE || '/kiranalang').replace(/\/$/, '');
const isLatest = docsBase === '/kiranalang';

const headTags = [
  {
    tag: 'meta',
    attrs: {
      name: 'google-site-verification',
      content: '59pdbV_lv1MNs9RVvuf3oJdwiEeBDFTIdBkjIcXxIVA',
    },
  },
  {
    tag: 'script',
    attrs: {
      src: `${docsBase}/run-in-playground.js`,
      defer: true,
    },
  },
];

// SEO protection: only the canonical latest site (/kiranalang/) is indexed.
// /dev/ and archived /vX.Y/ builds emit noindex,follow to avoid duplicate-content penalties.
if (!isLatest) {
  headTags.push({
    tag: 'meta',
    attrs: {
      name: 'robots',
      content: 'noindex, follow',
    },
  });
}

export default defineConfig({
  site: 'https://rvanveshana.github.io',
  base: docsBase,
  integrations: [
    starlight({
      title: 'KiranaLang',
      logo: {
        src: './src/assets/kirana-logo.svg',
        alt: 'KiranaLang',
      },
      favicon: '/favicon.svg',
      description:
        'Official documentation for KiranaLang: getting started, complete data type references, language features, file handling, standard library APIs, VS Code extension, and native AOT builds.',
      expressiveCode: {
        shiki: {
          langs: [kiranaGrammar],
        },
      },
      head: headTags,
      customCss: ['./src/styles/custom.css'],
      components: {
        SocialIcons: './src/components/VersionSelect.astro',
      },
      tableOfContents: { minHeadingLevel: 2, maxHeadingLevel: 3 },
      social: [
        { icon: 'github', label: 'GitHub', href: 'https://github.com/rvanveshana/kiranalang' },
      ],
      editLink: {
        baseUrl: 'https://github.com/rvanveshana/kiranalang/edit/main/website/',
      },
      sidebar: [
        {
          label: 'Getting Started',
          items: [
            { label: 'Installation', slug: 'getting-started/installation' },
            { label: 'Quickstart', slug: 'getting-started/quickstart' },
            { label: 'Comments & Syntax', slug: 'getting-started/comments-and-syntax' },
            { label: 'Language Profiles (en / kn / knu)', slug: 'getting-started/trilingual-profiles' },
          ],
        },
        {
          label: 'Data Types',
          items: [
            { label: 'Types, Variables & Conversions', slug: 'types/overview' },
            { label: 'Numbers (int, float & range)', slug: 'types/numbers' },
            { label: 'Booleans & None', slug: 'types/booleans-and-none' },
            { label: 'Strings (str)', slug: 'types/strings' },
            { label: 'Lists (list)', slug: 'types/lists' },
            { label: 'Tuples (tuple)', slug: 'types/tuples' },
            { label: 'Sets (set)', slug: 'types/sets' },
            { label: 'Dictionaries (dict)', slug: 'types/dictionaries' },
          ],
        },
        {
          label: 'Language Features',
          items: [
            { label: 'Operators & Precedence', slug: 'language/operators' },
            { label: 'Control Flow', slug: 'language/control-flow' },
            { label: 'Functions & Closures', slug: 'language/functions-and-closures' },
            { label: 'Classes & Objects', slug: 'language/classes-and-objects' },
            { label: 'Context Managers & File Handling', slug: 'language/context-managers-and-files' },
            { label: 'Decorators & Reflection', slug: 'language/decorators-and-reflection' },
            { label: 'Errors & Exceptions', slug: 'language/errors-and-exceptions' },
            { label: 'Concurrency & Shared Memory', slug: 'language/concurrency' },
            { label: 'Modules, Projects & Testing', slug: 'language/modules-and-projects' },
          ],
        },
        {
          label: 'Standard Library',
          items: [
            { label: 'Overview', slug: 'stdlib/overview' },
            { label: 'kirana.files', slug: 'stdlib/files' },
            { label: 'kirana.time', slug: 'stdlib/time' },
            { label: 'kirana.math', slug: 'stdlib/math' },
            { label: 'kirana.collections', slug: 'stdlib/collections' },
            { label: 'kirana.json', slug: 'stdlib/json' },
            { label: 'kirana.tasks', slug: 'stdlib/tasks' },
            { label: 'kirana.testing', slug: 'stdlib/testing' },
            { label: 'kirana.http', slug: 'stdlib/http' },
            { label: 'kirana.net', slug: 'stdlib/net' },
            { label: 'kirana.process', slug: 'stdlib/process' },
            { label: 'kirana.buffers', slug: 'stdlib/buffers' },
            { label: 'kirana.ffi', slug: 'stdlib/ffi' },
            { label: 'kirana.inspect', slug: 'stdlib/inspect' },
          ],
        },
        {
          label: 'Tooling & Ecosystem',
          items: [
            { label: 'VS Code Extension', slug: 'tooling/vscode-extension' },
            { label: 'CLI & Debugger', slug: 'tooling/cli-and-debugger' },
            { label: 'Building Binaries, Shared Libs & FFI', slug: 'tooling/building-and-targets' },
            { label: 'Native AOT & Benchmarks', slug: 'tooling/aot-and-benchmarks' },
            { label: 'WASM Playground', slug: 'tooling/wasm-playground' },
          ],
        },
      ],
    }),
  ],
});
