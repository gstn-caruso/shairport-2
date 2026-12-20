# RTSP protocol handler. This file is part of Shairport Sync
# Copyright (c) James Laird 2013
#
# Modifications, including those associated with audio synchronization, multithreading and
# metadata handling copyright (c) Mike Brady 2014--2026
# All rights reserved.
#
# Permission is hereby granted, free of charge, to any person
# obtaining a copy of this software and associated documentation
# files (the "Software"), to deal in the Software without
# restriction, including without limitation the rights to use,
# copy, modify, merge, publish, distribute, sublicense, and/or
# sell copies of the Software, and to permit persons to whom the
# Software is furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be
# included in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
# EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES
# OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
# HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
# WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
# FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
# OTHER DEALINGS IN THE SOFTWARE.

module Shairport2
  module Pairing
    module FairPlaySetup
      FIRST_REPLIES = [
        %w[
          46504c59030102000000008202000f9f3f9e0a2521dbdf312ab2bfb29e8d232b6376a8c8
          18701d22ae93d82737feaf9db4fdf41c2dba9d1f49caaabf6591ac1f7bc6f7e0663d21af
          e01565953eab81f418ceed095adb7c3d0e254909a79831d49c3982973434facb42c63a1c
          d911a6fe941a8a6d4a743b46c3a7649e44c78955e49d8155009549c4e2f7a3f6d5ba
        ].join,
        %w[
          46504c5903010200000000820201cf32a25714b2524f8aa0ad7af164e37bcf4424e20004
          7efc0ad67afcd95ded1c2730bb591b962ed63a9c4ded88ba8fc78de64d91ccfd5c7b56da
          88e31f5cceafc7431995a01665a54e1939d25b94db64b9e45d8d063e1e6af07e9656162b
          0efa404275ea5a44d9591c7256b9fbe6513898b80227721988571650942ad946688a
        ].join,
        %w[
          46504c5903010200000000820202c169a352eeed35b18cdd9c58d64f16c1519a89eb5317
          bd0d4336cd68f638ff9d016a5b52b7fa9216b2b65482c78444118121a2c7fed83db7119e
          9182aad7d18c7063e2a457555910af9e0efc76347d164043807f581ee4fbe42ca9dedc1b
          5eb2a3aa3d2ecd59e7eee70b3629f22afd161d877353ddb99adc8e07006e56f850ce
        ].join,
        %w[
          46504c59030102000000008202039001e1727e0f57f9f5880db104a6257a23f5cfff1abb
          e1e93045251afb97eb9fc0011ebe0f3a81df5b691d76acb2f7a5c708e3d328f56bb39dbd
          e5f29c8a17f481487e3ae863c678325422e6f78e166d18aa7fd636258bce28726f661f73
          8893ce44311e4be6c0535193e5ef72e8686233729c227d820c999445d89246c8c359
        ].join,
      ].map { |hex| [hex].pack("H*").freeze }.freeze
      SECOND_HEADER = "FPLY\x03\x01\x04\x00\x00\x00\x00\x14".b.freeze

      # The reference logs unsupported version/type but chooses the reply by
      # sequence and mode. Truncated inputs cannot supply the required fields.
      def self.respond(request)
        case request.getbyte(6)
        when 1
          mode = request.getbyte(14)
          FIRST_REPLIES[mode]&.dup if mode
        when 3
          SECOND_HEADER + request.byteslice(-20, 20) if request.bytesize >= 20
        end
      end
    end
  end
end
