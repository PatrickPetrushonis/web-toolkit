// Hand-authored per project, not auto-applied - see manifest.json's
// hand_authored list. Defines this project's own content collection
// schema; there is no baseline schema that fits every astro-static
// project (a serial-fiction site's chapter frontmatter is a different
// shape than a blog's post frontmatter, for example).
//
// Lives at src/content.config.ts (src/ root, no subfolder), with a
// loader per collection and `z` from 'astro/zod', the same form
// patrick-petrushonis builds with.
import { defineCollection } from 'astro:content';
import { z } from 'astro/zod';
import { glob } from 'astro/loaders';

const example = defineCollection({
  loader: glob({ pattern: '**/*.md', base: './src/content/example' }),
  schema: z.object({
    title: z.string(),
  }),
});

export const collections = { example };
