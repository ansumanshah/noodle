import type { Metadata } from 'next'

import { AppsPage } from '@/components/apps/AppsPage'
import { intro } from '@/components/apps/apps'

export const metadata: Metadata = {
  title: 'All four apps',
  description: intro.description,
  alternates: { canonical: '/apps/' },
}

export default function Page() {
  return <AppsPage self="noodle" />
}
