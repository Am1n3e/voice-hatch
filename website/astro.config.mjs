import { defineConfig } from 'astro/config';
import { readFileSync } from 'node:fs';
import starlight from '@astrojs/starlight';
import { unified } from '@astrojs/markdown-remark';

const { repository } = JSON.parse(readFileSync(new URL('../release.json', import.meta.url), 'utf8'));
const base = (process.env.SITE_BASE || '').replace(/\/$/, '');

// Prefix Markdown/MDX links and images without duplicating deployment paths
// throughout the documentation. Absolute external links are untouched.
function prefixMarkdownLinks() {
  return (tree) => {
    function visit(node) {
      if (['link', 'image', 'definition'].includes(node.type) &&
          typeof node.url === 'string' && /^\/(?!\/)/.test(node.url)) {
        node.url = base + node.url;
      }
      node.children?.forEach(visit);
    }
    visit(tree);
  };
}

export default defineConfig({
  output: 'static',
  site: process.env.SITE_URL,
  base: base || '/',
  markdown: { processor: unified({ remarkPlugins: [prefixMarkdownLinks] }) },
  integrations: [
    starlight({
      title: 'VoiceHatch',
      disable404Route: true,
      favicon: '/voicehatch.svg',
      description: 'Documentation for VoiceHatch, a local-first dictation app for macOS.',
      social: [{ icon: 'github', label: 'GitHub repository', href: repository }],
      customCss: ['./src/styles/docs.css'],
      components: { ThemeProvider: './src/components/DocsThemeProvider.astro' },
      expressiveCode: { themes: ['github-light', 'github-dark'] },
      sidebar: [
        { label: 'Getting started', items: [
          { label: 'Overview', slug: 'docs' },
          { label: 'Installation', slug: 'docs/getting-started' },
          { label: 'Dictation', slug: 'docs/dictation' },
        ] },
        { label: 'Configuration', items: [
          { label: 'Configuration file', slug: 'docs/configuration' },
          { label: 'Profiles', slug: 'docs/profiles' },
          { label: 'Conversation context', slug: 'docs/context' },
        ] },
        { label: 'CLI & agents', items: [
          { label: 'CLI reference', slug: 'docs/cli' },
          { label: 'Agent questions', slug: 'docs/questions' },
        ] },
        { label: 'Help', items: [
          { label: 'Troubleshooting', slug: 'docs/troubleshooting' },
          { label: 'Privacy', link: '/privacy/' },
          { label: 'Downloads', link: '/download/' },
          { label: 'Changelog', link: '/changelog/' },
        ] },
      ],
    }),
  ],
});
