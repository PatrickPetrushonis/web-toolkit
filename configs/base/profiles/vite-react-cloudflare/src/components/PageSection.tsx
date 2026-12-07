import type { ReactNode } from 'react';

// Standard content section: the width-limited, padded block every page uses.
export function PageSection({ children }: { children: ReactNode }) {
  return (
    <div className="section__container">
      <div className="section__content">{children}</div>
    </div>
  );
}
