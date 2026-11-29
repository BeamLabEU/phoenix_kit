<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0"
  xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
  xmlns:sitemap="http://www.sitemaps.org/schemas/sitemap/0.9"
  exclude-result-prefixes="sitemap">

  <xsl:output method="html" indent="yes" encoding="UTF-8"/>

  <xsl:template match="/">
    <html>
      <head>
        <title>Sitemap</title>
        <link rel="stylesheet" href="__SITEMAP_CSS__"/>
      </head>
      <body>
        <h1>Sitemap</h1>
        <p class="count"><xsl:value-of select="count(sitemap:urlset/sitemap:url)"/> URLs</p>
        <ul>
          <xsl:for-each select="sitemap:urlset/sitemap:url">
            <xsl:sort select="sitemap:loc"/>
            <li>
              <a href="{sitemap:loc}"><xsl:value-of select="sitemap:loc"/></a>
            </li>
          </xsl:for-each>
        </ul>
        <footer>PhoenixKit Sitemap</footer>
      </body>
    </html>
  </xsl:template>

</xsl:stylesheet>
