import type { Metadata } from 'next'

import { AppsPage } from '@/components/apps/AppsPage'
import { intro } from '@/components/apps/apps'
import { PageSchema } from '@/components/site/PageSchema'

export const metadata: Metadata = {
  title: 'All four apps',
  description: intro.description,
  alternates: { canonical: '/apps/' },
}

export default function Page() {
  return (
    <>
      <PageSchema path="/apps/" name="All four apps" description={intro.description} aboutNoodle={false} />
      <AppsPage self="noodle" />
    </>
  )
}
