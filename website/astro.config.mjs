import fs from 'node:fs';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

const kiranaGrammarPath = fileURLToPath(
  new URL('./src/grammars/kirana.tmLanguage.json', import.meta.url)
);
const kiranaGrammar = {
  ...JSON.parse(fs.readFileSync(kiranaGrammarPath, 'utf8')),
  name: 'kirana',
  aliases: ['kiranalang', 'krn'],
};

const siteOrigin = 'https://rvanveshana.github.io';
const docsBase = (process.env.DOCS_BASE || '/kiranalang').replace(/\/$/, '');
const isLatest = docsBase === '/kiranalang';
const ogImageUrl = `${siteOrigin}${docsBase}/og-card.svg`;

const softwareSchema = JSON.stringify({
  '@context': 'https://schema.org',
  '@type': 'SoftwareApplication',
  name: 'KiranaLang',
  applicationCategory: 'DeveloperApplication',
  operatingSystem: 'Windows, Linux, macOS, WebAssembly, ARM Cortex-M, RISC-V',
  url: `${siteOrigin}/kiranalang/`,
  codeRepository: 'https://github.com/rvanveshana/kiranalang',
  license: 'https://opensource.org/licenses/MIT',
  description:
    'Pythonic programming language with gradual typing, 100% Native AOT parity, zero-GC bare-metal embedded firmware compilation (.bin/.hex), deterministic cleanup, C-ABI FFI, KiranaUI native desktop ecosystem, and English/Kannada/Kanglish syntax profiles.',
});

const headTags = [
  {
    tag: 'meta',
    attrs: {
      name: 'google-site-verification',
      content: '59pdbV_lv1MNs9RVvuf3oJdwiEeBDFTIdBkjIcXxIVA',
    },
  },
  {
    tag: 'meta',
    attrs: { name: 'theme-color', content: '#0a0a0c' },
  },
  {
    tag: 'meta',
    attrs: { property: 'og:type', content: 'website' },
  },
  {
    tag: 'meta',
    attrs: { property: 'og:site_name', content: 'KiranaLang' },
  },
  {
    tag: 'meta',
    attrs: { property: 'og:image', content: ogImageUrl },
  },
  {
    tag: 'meta',
    attrs: { name: 'twitter:card', content: 'summary_large_image' },
  },
  {
    tag: 'meta',
    attrs: { name: 'twitter:image', content: ogImageUrl },
  },
  {
    tag: 'link',
    attrs: {
      rel: 'alternate',
      type: 'text/plain',
      title: 'KiranaLang LLMs.txt',
      href: `${docsBase}/llms.txt`,
    },
  },
  {
    tag: 'script',
    attrs: { type: 'application/ld+json' },
    content: softwareSchema,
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
  site: siteOrigin,
  base: docsBase,
  trailingSlash: 'always',
  compressHTML: true,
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
        TableOfContents: './src/components/TableOfContentsWithSponsor.astro',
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
            { label: 'Programming from Zero (Beginners)', slug: 'getting-started/programming-basics' },
            { label: 'Quickstart (5 Minutes)', slug: 'getting-started/quickstart' },
            { label: 'Comments & Syntax', slug: 'getting-started/comments-and-syntax' },
            { label: 'Language Profiles (en / kn / knu)', slug: 'getting-started/trilingual-profiles' },
          ],
        },
        {
          label: 'Tutorials',
          items: [
            { label: 'Part 1: CLI Task Tracker', slug: 'tutorials/01-cli-task-manager' },
            { label: 'Part 2: HTTP JSON API Service', slug: 'tutorials/02-http-json-service' },
            { label: 'Part 3: Testing, Linting & Native AOT', slug: 'tutorials/03-native-aot-and-testing' },
            { label: 'Part 4: Bare-Metal Embedded Firmware', slug: 'tutorials/04-embedded-firmware' },
          ],
        },
        {
          label: 'How-to Guides',
          items: [
            { label: 'Error Handling Patterns', slug: 'how-to/error-handling-patterns' },
            { label: 'C FFI Bindings & Native Buffers', slug: 'how-to/c-ffi-bindings' },
            { label: 'Concurrent Pipelines & Worker Pools', slug: 'how-to/concurrent-pipelines' },
            { label: 'File & Binary I/O', slug: 'how-to/file-and-binary-io' },
            { label: 'Testing, Linting & CI Automation', slug: 'how-to/testing-and-ci' },
            { label: 'Performance Tuning & Native AOT', slug: 'how-to/performance-and-aot' },
            { label: 'Trilingual Development (en / kn / knu)', slug: 'how-to/trilingual-development' },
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
            { label: 'Memory, Performance & Execution Modes', slug: 'language/memory-and-performance' },
            { label: 'Modules, Projects & Testing', slug: 'language/modules-and-projects' },
          ],
        },
        {
          label: 'Standard Library',
          items: [
            { label: 'Overview (All 16 Modules)', slug: 'stdlib/overview' },
            { label: 'kirana.path', slug: 'stdlib/path' },
            { label: 'kirana.files', slug: 'stdlib/files' },
            { label: 'kirana.regex', slug: 'stdlib/regex' },
            { label: 'kirana.sys', slug: 'stdlib/sys' },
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
            { label: 'Generated Stdlib API (KDoc)', link: 'https://rvanveshana.github.io/kiranalang/api/latest/' },
          ],
        },
        {
          label: 'Tooling & Ecosystem',
          items: [
            { label: 'Official Ecosystem Libraries', slug: 'tooling/ecosystem' },
            { label: 'KEP Standards, KiranaLint & KiranaDoc', slug: 'tooling/kep-standards' },
            { label: 'Project Architecture & Guidelines', slug: 'tooling/project-architecture' },
            { label: 'VS Code Extension', slug: 'tooling/vscode-extension' },
            { label: 'CLI & Debugger', slug: 'tooling/cli-and-debugger' },
            { label: 'Building Binaries, Shared Libs & FFI', slug: 'tooling/building-and-targets' },
            { label: 'Embedded & Microcontrollers (--embedded)', slug: 'tooling/embedded-and-board-maps' },
            { label: 'Native AOT & Benchmarks', slug: 'tooling/aot-and-benchmarks' },
            { label: 'WASM Playground', slug: 'tooling/wasm-playground' },
            { label: 'Sponsors & Contributing', slug: 'tooling/sponsors' },
            { label: 'Changelog', slug: 'changelog' },
          ],
        },
      ],
    }),
  ],
});
