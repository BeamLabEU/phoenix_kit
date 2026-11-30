<?xml version="1.0" encoding="UTF-8"?>
<xsl:stylesheet version="1.0"
  xmlns:xsl="http://www.w3.org/1999/XSL/Transform"
  xmlns:sitemap="http://www.sitemaps.org/schemas/sitemap/0.9"
  exclude-result-prefixes="sitemap">

  <xsl:output method="html" indent="yes" encoding="UTF-8"/>

  <xsl:template match="/">
    <html>
      <head>
        <title>Sitemap Index</title>
        <link rel="stylesheet" href="__SITEMAP_CSS__"/>
      </head>
      <body>
        <h1>Sitemap Index</h1>
        <p class="info">
          <xsl:value-of select="count(sitemap:sitemapindex/sitemap:sitemap)"/> sitemap files
        </p>
        <ul>
          <xsl:for-each select="sitemap:sitemapindex/sitemap:sitemap">
            <li>
              <a href="{sitemap:loc}"><xsl:value-of select="sitemap:loc"/></a>
            </li>
          </xsl:for-each>
        </ul>
      </body>
    </html>
  </xsl:template>

</xsl:stylesheet>
