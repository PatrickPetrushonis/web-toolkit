import type { MouseEvent } from 'react';
import { Link, useLocation } from 'react-router-dom';

import { useScrolledPast } from '../hooks/useScrolledPast';
import { HEADER_LOGO_TEXT } from '../utils/header.config';
import { scrollToTop } from '../utils/scrollToTop';
import { THEME_TOGGLE } from '../utils/theme';
import { Nav } from './Nav';
import { ThemeToggle } from './ThemeToggle';

// Fixed brand bar. .header-container--slim is set past 100px of scroll.
// The logo scrolls to the top on the home page and links home elsewhere.
// ThemeToggle renders only when THEME_TOGGLE is on (utils/theme.ts).
// Nav renders the menu listed in HEADER_NAV (utils/nav.config.ts), and nothing for an empty list.
export function Header() {
  const slim = useScrolledPast(100);
  const isHomePage = useLocation().pathname === '/';

  const handleLogoClick = (event: MouseEvent<HTMLAnchorElement>) => {
    event.preventDefault();
    scrollToTop();
  };

  return (
    <div
      className={slim ? 'header-container fixed header-container--slim' : 'header-container fixed'}
      id="site-header"
    >
      <div className="header-controls">
        <div className="header-logo">
          {isHomePage ? (
            <a className="button" href="#section-top" onClick={handleLogoClick}>
              {HEADER_LOGO_TEXT}
            </a>
          ) : (
            <Link className="button" to="/">
              {HEADER_LOGO_TEXT}
            </Link>
          )}
        </div>

        <Nav />

        {THEME_TOGGLE && <ThemeToggle />}
      </div>
    </div>
  );
}
