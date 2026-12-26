import { useState } from 'react';
import type { MouseEvent } from 'react';
import { Link, useLocation } from 'react-router-dom';

import { useScrolledPast } from '../hooks/useScrolledPast';
import { HEADER_LOGO_CLASS, HEADER_LOGO_TEXT } from '../utils/header.config';
import { scrollToTop } from '../utils/scrollToTop';
import { THEME_TOGGLE } from '../utils/theme';
import { Nav } from './Nav';
import { ThemeToggle } from './ThemeToggle';

// Fixed brand bar. .header-container--slim is set past 100px of scroll.
// The logo scrolls to the top on the home page and links home elsewhere.
// ThemeToggle renders only when THEME_TOGGLE is on (utils/theme.ts).
// Nav renders the menu listed in HEADER_NAV (utils/nav.config.ts), and nothing for an empty list.
// The logo closes an open menu.
export function Header() {
  const slim = useScrolledPast(100);
  const [menuOpen, setMenuOpen] = useState(false);
  const isHomePage = useLocation().pathname === '/';

  const handleLogoClick = (event: MouseEvent<HTMLAnchorElement>) => {
    event.preventDefault();
    scrollToTop();
    setMenuOpen(false);
  };

  return (
    <header
      className={slim ? 'header-container fixed header-container--slim' : 'header-container fixed'}
      id="site-header"
    >
      <div className="header-controls">
        <div className="header-logo">
          {isHomePage ? (
            <a className={HEADER_LOGO_CLASS} href="#section-top" onClick={handleLogoClick}>
              {HEADER_LOGO_TEXT}
            </a>
          ) : (
            <Link className={HEADER_LOGO_CLASS} to="/" onClick={() => setMenuOpen(false)}>
              {HEADER_LOGO_TEXT}
            </Link>
          )}
        </div>

        <Nav open={menuOpen} onOpenChange={setMenuOpen} />

        {THEME_TOGGLE && <ThemeToggle />}
      </div>
    </header>
  );
}
