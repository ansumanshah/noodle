import { InView } from '@/components/motion/InView';
import type { Shot } from '@/lib/media';

interface ScreenshotProps {
  shot: Shot;
  alt: string;
  priority?: boolean;
}

// Both themes ship; the site's .dark class picks one, so the image follows the theme toggle, not
// only the OS. Priority marks LCP frames eager with high fetch priority.
export function Screenshot({ shot, alt, priority }: ScreenshotProps) {
  const common = {
    width: 2400,
    height: 1355,
    decoding: 'async' as const,
    loading: priority ? ('eager' as const) : ('lazy' as const),
    fetchPriority: priority ? ('high' as const) : undefined,
  };
  return (
    <InView className="shot-float relative">
      <img {...common} src={shot.light} alt={alt} className="block h-auto w-full dark:hidden" />
      <img {...common} src={shot.dark} alt={alt} className="hidden h-auto w-full dark:block" />
    </InView>
  );
}
