import { ogImage, ogSize } from '@/lib/og';
import { siteConfig } from '@/lib/site';

export const dynamic = 'force-static';
export const alt = siteConfig.description;
export const size = ogSize;
export const contentType = 'image/png';

export default function Image() {
  return ogImage();
}
