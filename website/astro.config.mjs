import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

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
      description:
        'Official documentation for KiranaLang: bytecode VM, native AOT, trilingual syntax profiles, typed buffers, C-ABI FFI, HTTP/TLS runtime, process control, and standard library reference.',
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
            { label: 'Decorators & Metadata', slug: 'guide/decorators-and-metadata' },
            { label: 'Strings & Collections', slug: 'guide/collections-and-strings' },
            { label: 'Classes & Context Managers', slug: 'guide/classes-and-oop' },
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
            { label: 'Value & Memory Model', slug: 'reference/memory-model' },
            { label: 'Native C-ABI & FFI Specification', slug: 'reference/native-abi-ffi' },
            { label: 'Module Resolution & Search Paths', slug: 'reference/module-resolution' },
          ],
        },
        {
          label: 'Standard Library API',
          items: [
            { label: 'Core Modules', slug: 'stdlib/standard-library' },
            { label: 'kirana.files', slug: 'stdlib/files' },
            { label: 'kirana.process', slug: 'stdlib/process' },
            { label: 'kirana.http', slug: 'stdlib/http' },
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
            { label: 'Release & Packaging Guide', slug: 'tooling/release-and-packaging' },
          ],
        },
      ],
    }),
  ],
});
