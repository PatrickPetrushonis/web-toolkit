import { useEffect, useLayoutEffect, useRef } from 'react';
import type { ReactNode } from 'react';
import { useLocation } from 'react-router-dom';

import { useElementHeight } from '../hooks/useElementHeight';
import { FOOTER_RESERVE } from '../utils/footer.config';
import { SITE_NAME } from '../utils/layout.config';
import { Footer } from './Footer';
import { Header } from './Header';
import { ScrollToTop } from './ScrollToTop';

interface LayoutProps {
  pagename: string;
  children: ReactNode;
}

export function Layout({ pagename, children }: LayoutProps) {
  const [footerRef, footerHeight] = useElementHeight<HTMLElement>(FOOTER_RESERVE);
  const { pathname, hash } = useLocation();
  const previousPath = useRef<string | null>(null);

  // A new page opens at its top before it paints. The first render keeps the browser's position.
  useLayoutEffect(() => {
    if (previousPath.current !== null && previousPath.current !== pathname) window.scrollTo(0, 0);
    previousPath.current = pathname;
  }, [pathname]);

  // When the address names an element (/#id), the page scrolls to it after a short delay, so the
  // element exists. The scroll is smooth unless the visitor asks for reduced motion.
  useEffect(() => {
    if (!hash) return;
    const timer = window.setTimeout(() => {
      const reduced = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
      const target = document.getElementById(hash.slice(1));
      target?.scrollIntoView({ behavior: reduced ? 'auto' : 'smooth' });
    }, 100);
    return () => window.clearTimeout(timer);
  }, [pathname, hash]);

  useEffect(() => {
    document.title = `${SITE_NAME} - ${pagename}`;
  }, [pagename]);

  return (
    <>
      {/* .main-container is position: relative, which the footer's
          position: absolute; bottom: 0 resolves against. */}
      <div className="main-container">
        <a className="skip-link" href="#main">
          Skip to main content
        </a>
        <div id="section-top" className="main-content">
          <Header />

          <main id="main" tabIndex={-1}>
            {children}
          </main>

          <ScrollToTop />

          <Footer ref={footerRef} />
        </div>
      </div>

      {/* The footer is out of normal flow, so this rule reserves its measured
          height below the content (the box FOOTER_RESERVE names). It is a
          stylesheet rule, not an inline style on #section-top. */}
      {footerHeight > 0 && (
        <style id="footer-padding-style">{`#section-top { padding-bottom: ${footerHeight}px; } #section-top .content { min-height: calc(100vh - ${footerHeight}px); }`}</style>
      )}
    </>
  );
}
