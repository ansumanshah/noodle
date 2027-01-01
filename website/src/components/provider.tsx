'use client';
import { RootProvider } from 'fumadocs-ui/provider/next';
import type { SharedProps } from 'fumadocs-ui/contexts/search';
import { lazy, useState, type ReactNode } from 'react';

// The dialog and its search index load on first open, not with the page.
const LoadedDialog = lazy(() => import('@/components/search'));

// Fumadocs mounts the dialog with the page, so hold it back until someone opens it.
function SearchDialog(props: SharedProps) {
  const [opened, setOpened] = useState(false);
  if (props.open && !opened) setOpened(true);
  return opened ? <LoadedDialog {...props} /> : null;
}

export function Provider({ children }: { children: ReactNode }) {
  return <RootProvider theme={{ defaultTheme: 'dark', enableSystem: false }} search={{ SearchDialog }}>{children}</RootProvider>;
}
