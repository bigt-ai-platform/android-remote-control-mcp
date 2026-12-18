import { geoLocationManager } from '@kit.LocationKit';
import {
  addProp,
  ArgReader,
  bool,
  errorResult,
  JsonSchema,
  messageOf,
  schemaObject,
  toToolSchema,
  ToolHandler,
  untrustedTextResult,
} from './ToolTypes';
import { CallToolResult, ToolDefinition } from '../data/Models';

interface LocationJson {
  latitude: number;
  longitude: number;
  accuracy_meters: number;
  street: string | null;
}

export class LocationTools {
  register(handlers: Array<ToolHandler>): void {
    const schema = schemaObject();
    addProp(schema, 'fresh_fix', bool('Asks for a new position.'), false);
    this.addTool(handlers, 'get_location', 'Returns the current or last known location.', schema, async (args) => {
      const reader = new ArgReader(args);
      const fresh = reader.raw('fresh_fix');
      if (fresh !== undefined && typeof fresh !== 'boolean') {
        throw new Error('fresh_fix: expected a boolean');
      }
      let location: geoLocationManager.Location;
      try {
        if (fresh === true) {
          const request: geoLocationManager.CurrentLocationRequest = {
            priority: geoLocationManager.LocationRequestPriority.FIRST_FIX,
            scenario: geoLocationManager.LocationRequestScenario.DAILY_LIFE_SERVICE,
            timeoutMs: 10000,
          };
          location = await geoLocationManager.getCurrentLocation(request);
        } else {
          location = geoLocationManager.getLastLocation();
        }
      } catch (error) {
        const msg = messageOf(error as Object);
        if (msg.toLowerCase().includes('permission') || msg.includes('201')) {
          throw new Error('Permission denied: precise location permission is not granted');
        }
        throw new Error(`Action failed: location could not be read (${msg})`);
      }
      let street: string | null = null;
      try {
        const addresses = await geoLocationManager.getAddressesFromLocation({
          latitude: location.latitude,
          longitude: location.longitude,
          maxItems: 1,
          locale: 'en',
        });
        if (addresses.length > 0) {
          const address = addresses[0];
          const parts: Array<string> = [];
          if (address.placeName !== undefined && address.placeName.length > 0) parts.push(address.placeName);
          if (address.administrativeArea !== undefined && address.administrativeArea.length > 0) parts.push(address.administrativeArea);
          if (address.locality !== undefined && address.locality.length > 0) parts.push(address.locality);
          if (parts.length > 0) {
            street = parts.join(', ');
          }
        }
      } catch (error) {
        street = null;
      }
      const result: LocationJson = {
        latitude: location.latitude,
        longitude: location.longitude,
        accuracy_meters: location.accuracy,
        street,
      };
      return untrustedTextResult(JSON.stringify(result));
    });
  }

  private addTool(handlers: Array<ToolHandler>, name: string, description: string, schema: JsonSchema, handler: (args: Record<string, Object>) => Promise<CallToolResult>): void {
    handlers.push(new ToolHandler(
      new ToolDefinition(name, description, toToolSchema(schema)),
      async (args: Record<string, Object>): Promise<CallToolResult> => {
        try {
          return await handler(args);
        } catch (error) {
          return errorResult(messageOf(error as Object));
        }
      },
    ));
  }
}
