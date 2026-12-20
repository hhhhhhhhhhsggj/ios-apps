// 构建时由 esbuild 打包成 window.DSHDEPS（IIFE），运行时无需联网
import * as React from 'react';
import * as ReactDOM from 'react-dom';
import * as ReactDOMClient from 'react-dom/client';
import * as primitives from '@deepseek-ai/dsh-client-ui-primitives';

export { React, ReactDOM, ReactDOMClient, primitives };
