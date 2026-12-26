import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

const docsBase = process.env.DOCS_BASE || '/kiranalang';
const docsVersion = process.env.DOCS_VERSION || 'dev';

export default defineConfig({
  site: 'https://rvanveshana.github.io',
  base: docsBase,
  integrations: [
    starlight({
      title: `KiranaLang (${docsVersion})`,
      description:
        'Lightweight, fast, open-source bilingual (Kannada Unicode, Kanglish & English) programming language built in Zig with colorless async/await, serverless HTTP, native AOT, and browser WASM.',
      customCss: ['./src/styles/custom.css'],
      tableOfContents: { minHeadingLevel: 2, maxHeadingLevel: 3 },
      social: [
        { icon: 'github', label: 'GitHub', href: 'https://github.com/rvanveshana/kiranalang' },
      ],
      editLink: {
        baseUrl: 'https://github.com/rvanveshana/kiranalang/edit/main/website/',
      },
      sidebar: [
        {
          label: 'Versions',
          items: [
            { label: 'Latest Stable (/)', link: 'https://rvanveshana.github.io/kiranalang/' },
            { label: 'Dev (main → /dev/)', link: 'https://rvanveshana.github.io/kiranalang/dev/' },
            { label: '▶ Live WASM Playground', link: `${docsBase.replace(/\/$/, '')}/playground/` },
          ],
        },
        {
          label: 'Getting Started',
          items: [
            { label: 'Installation & Setup', slug: 'getting-started/installation' },
            { label: 'Quickstart (Trilingual)', slug: 'getting-started/quickstart' },
            { label: 'Trilingual Keyword Reference', slug: 'getting-started/trilingual-guide' },
          ],
        },
        {
          label: 'Language Guide',
          items: [
            { label: 'Variables, Types & Operators', slug: 'guide/variables-and-types' },
            { label: 'Control Flow & Loops', slug: 'guide/control-flow' },
            { label: 'Functions & Closures', slug: 'guide/functions-and-closures' },
            { label: 'Strings & Collections', slug: 'guide/collections-and-strings' },
            { label: 'Classes, OOP & Contexts', slug: 'guide/classes-and-oop' },
            { label: 'Errors, Exceptions & Tracebacks', slug: 'guide/errors-and-exceptions' },
            { label: 'Colorless Async & Channels', slug: 'guide/async-and-concurrency' },
          ],
        },
        {
          label: 'Standard Library & Web',
          items: [
            { label: 'Modules & Imports', slug: 'stdlib/modules-and-imports' },
            { label: 'Standard Library Reference', slug: 'stdlib/standard-library' },
            { label: 'Web, Serverless CGI & HTTP', slug: 'stdlib/web-and-serverless' },
          ],
        },
        {
          label: 'Tooling & Performance',
          items: [
            { label: 'CLI, Debugger & Logging', slug: 'tooling/cli-and-debugger' },
            { label: 'Unit Testing Framework', slug: 'tooling/testing-framework' },
            { label: 'Native AOT & Benchmarks', slug: 'tooling/aot-and-benchmarks' },
          ],
        },
      ],
    }),
  ],
});
