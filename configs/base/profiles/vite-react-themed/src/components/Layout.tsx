import { useEffect } from 'react';
import type { ReactNode } from 'react';

import { useElementHeight } from '../hooks/useElementHeight';
import { SITE_NAME } from '../utils/layout.config';
import { Footer } from './Footer';
import { Header } from './Header';
import { ScrollToTop } from './ScrollToTop';

interface LayoutProps {
  pagename: string;
  children: ReactNode;
}

export function Layout({ pagename, children }: LayoutProps) {
  const [footerRef, footerHeight] = useElementHeight<HTMLDivElement>();

  useEffect(() => {
    document.title = `${SITE_NAME} - ${pagename}`;
  }, [pagename]);

  return (
    <>
      {/* .main-container is position: relative, which the footer's
          position: absolute; bottom: 0 resolves against. */}
      <div className="main-container">
        <div id="section-top" className="main-content">
          <Header />

          {children}

          <ScrollToTop />

          <Footer ref={footerRef} />
        </div>
      </div>

      {/* The footer is out of normal flow, so this rule reserves its measured
          height below the content. It is a stylesheet rule, not an inline
          style on #section-top. */}
      {footerHeight > 0 && (
        <style id="footer-padding-style">{`#section-top { padding-bottom: ${footerHeight}px; } #section-top .content { min-height: calc(100vh - ${footerHeight}px); }`}</style>
      )}
    </>
  );
}
