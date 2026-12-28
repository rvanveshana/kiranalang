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
        'Official user documentation for KiranaLang: language guide, language reference, complete standard library API, native AOT builds, HTTP/TLS runtime, and tooling.',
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
            { label: 'Language Profiles', slug: 'getting-started/trilingual-guide' },
            { label: 'Troubleshooting & FAQ', slug: 'getting-started/troubleshooting' },
          ],
        },
        {
          label: 'Language Guide',
          items: [
            { label: 'Variables & Types', slug: 'guide/variables-and-types' },
            { label: 'Control Flow', slug: 'guide/control-flow' },
            { label: 'Functions & Closures', slug: 'guide/functions-and-closures' },
            { label: 'Strings & Collections', slug: 'guide/collections-and-strings' },
            { label: 'Classes & Context Managers', slug: 'guide/classes-and-oop' },
            { label: 'Decorators & Metadata', slug: 'guide/decorators-and-metadata' },
            { label: 'Errors & Exceptions', slug: 'guide/errors-and-exceptions' },
            { label: 'Multi-Threading & Shared Memory', slug: 'guide/async-and-concurrency' },
            { label: 'Projects, Modules & Libraries', slug: 'guide/projects-and-libraries' },
          ],
        },
        {
          label: 'Language Reference',
          items: [
            { label: 'Lexical Structure & Indentation', slug: 'reference/lexical-structure' },
            { label: 'Operator Precedence & Semantics', slug: 'reference/operator-precedence' },
            { label: 'Built-In Functions & Methods', slug: 'reference/builtins' },
            { label: 'Values, Memory & Concurrency', slug: 'reference/memory-model' },
            { label: 'Module Resolution & Search Paths', slug: 'reference/module-resolution' },
            { label: 'Native C-ABI & FFI Specification', slug: 'reference/native-abi-ffi' },
          ],
        },
        {
          label: 'Standard Library',
          items: [
            { label: 'Overview', slug: 'stdlib/overview' },
            { label: 'kirana.math', slug: 'stdlib/math' },
            { label: 'kirana.collections', slug: 'stdlib/collections' },
            { label: 'kirana.json', slug: 'stdlib/json' },
            { label: 'kirana.files', slug: 'stdlib/files' },
            { label: 'kirana.time', slug: 'stdlib/time' },
            { label: 'kirana.tasks', slug: 'stdlib/tasks' },
            { label: 'kirana.testing', slug: 'stdlib/testing' },
            { label: 'kirana.http', slug: 'stdlib/http' },
            { label: 'kirana.process', slug: 'stdlib/process' },
            { label: 'kirana.buffers', slug: 'stdlib/buffers' },
            { label: 'kirana.ffi', slug: 'stdlib/ffi' },
            { label: 'kirana.inspect', slug: 'stdlib/inspect' },
          ],
        },
        {
          label: 'Tooling & Deployment',
          items: [
            { label: 'CLI & Debugger Reference', slug: 'tooling/cli-and-debugger' },
            { label: 'Building Binaries & Libraries', slug: 'tooling/building-and-targets' },
            { label: 'Editors & Language Server (LSP)', slug: 'tooling/editors-and-lsp' },
            { label: 'Testing Framework', slug: 'tooling/testing-framework' },
            { label: 'Native AOT & Benchmarks', slug: 'tooling/aot-and-benchmarks' },
            { label: 'WASM Playground', slug: 'tooling/wasm-playground' },
          ],
        },
      ],
    }),
  ],
});
