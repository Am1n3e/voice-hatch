import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';

export default defineConfig({
  output: 'static',
  site: process.env.SITE_URL,
  integrations: [
    starlight({
      title: 'VoiceHatch',
      favicon: '/voicehatch.svg',
      description: 'Documentation for VoiceHatch, a local-first dictation app for macOS.',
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
